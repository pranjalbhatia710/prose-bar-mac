"""Compare a persistent native x64 CPU decoder on the pinned speech set.

Download no audio outside the hosted job. Only IDs, counts and timings leave
the temporary directory. No transcripts are printed or staged.
"""
from base64 import b64encode
from hashlib import sha256, sha512
from pathlib import Path
from statistics import median
from time import perf_counter as now
import io
import json
import math
import os
import re
import struct
import subprocess as sp
import sys
import tempfile
import urllib.request
import wave
import zipfile

REVISION = "ed5d745623472f97cfc2e6c2916ee248798fc5a8"
WEIGHTS = "https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/" + REVISION + "/"
FILES = {
    "encoder.int8.onnx": (652282294, "1afbe69c1ffdabee94755f42e4daf1d93549131a3da11356bda84fcef0f2c479"),
    "decoder.int8.onnx": (11845274, "0222a86147299d4dee90edf95b6d13827edb42ad8b7c9cf0b2582f030937c0b5"),
    "joiner.int8.onnx": (6355277, "cbd02f3696e9944970111fb439d9c3fd365a80374565f13f2b9c7007d253fc98"),
    "tokens.txt": (93939, "d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d"),
}
PACKAGE = "org.k2fsa.sherpa.onnx"
BINARIES = {
    PACKAGE: (222100, "FybMHfyuF8TO63cL1UP/8genRgquKbtMgOX0droVKHPLbQ6Z9HcguPzaXYeEn0Lg6e97+Pyzf50JWIROfyEceQ=="),
    PACKAGE+".runtime.win-x64": (9050858, "KWHVuSTVUqYggfhbe0WTrn4m63tigejFlrffaZyBEiUKL5aKLXeuZCtbmNdHhiWWKyN5Au0DbA6D7JdMVgp/Bw==")
}


def check(ok, message):
    if not ok:
        raise ValueError(message)


def build(folder):
    for pkg, (size, expected) in BINARIES.items():
        url = "https://api.nuget.org/v3-flatcontainer/{0}/2.0.4/{0}.2.0.4.nupkg".format(pkg)
        with urllib.request.urlopen(url, timeout=25) as link:
            data = link.read(size+1)
        check(len(data) == size and b64encode(sha512(data).digest()).decode() == expected, "Wrong package digest")
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            for item in archive.namelist():
                if re.fullmatch(r'lib/net45/sherpa-onnx\.dll|runtimes/win-x64/native/[\w.-]+\.dll', item):
                    payload = archive.read(item)
                    name = Path(item).name
                    print(name, len(payload), sha256(payload).hexdigest())
                    with (folder / name).open("xb") as out:
                        out.write(payload)
    csc = Path(os.environ["WINDIR"]) / "Microsoft.NET/Framework64/v4.0.30319/csc.exe"
    source = Path(__file__).resolve().with_name("ProseDecoder.cs")
    sp.run([csc, "/nologo", "/target:exe", "/platform:x64", "/warnaserror+", "/optimize+",
            "/reference:sherpa-onnx.dll", "/out:ProseDecoder.exe", source], cwd=folder, check=True)
    for name, (size, expected) in FILES.items():
        digest = sha256()
        with urllib.request.urlopen(WEIGHTS+name, timeout=60) as link, (folder/name).open("xb") as out:
            while chunk := link.read(1024*1024):
                check(out.tell() + len(chunk) <= size, "Model too large")
                digest.update(chunk)
                out.write(chunk)
            check(out.tell() == size and digest.hexdigest() == expected, "Wrong weights")
        print("Verified", name)


def edits(a, b):
    x, y = [re.findall(r"[^\W_]+(?:'[^\W_]+)*", t.lower().replace("’", "'")) for t in (a, b)]
    prev = list(range(len(y)+1))
    for i, word in enumerate(x):
        row = [i+1]
        for j, guess in enumerate(y):
            row.append(min(row[-1]+1, prev[j+1]+1, prev[j]+(word != guess)))
        prev = row
    return len(x), prev[-1]


def query(proc, pcm):
    proc.stdin.write(struct.pack("<i", len(pcm)) + pcm)
    proc.stdin.flush()
    size, = struct.unpack("<i", proc.stdout.read(4))
    check(0 <= size <= 65536, "Unexpected response")
    answer = proc.stdout.read(size)
    check(len(answer) == size, "Truncated response")
    return answer.decode("utf-8").strip()


def measure(folder, corpus):
    clips = json.loads((corpus / "manifest.json").read_text())["clips"]
    check(len(clips) == 16 and len(set(c["id"] for c in clips)) == 16, "Wrong speech split")
    start = now()
    proc = sp.Popen([folder/"ProseDecoder.exe", "--local-pcm"], cwd=folder, stdin=sp.PIPE, stdout=sp.PIPE)
    try:
        check(proc.stdout.read(4) == struct.pack("<i", 0x50525331), "No ready marker")
        setup = round((now()-start)*1000)
        rows = []
        for i, c in enumerate(clips):
            with wave.open(str(corpus / (c["id"]+".wav")), "rb") as wav:
                check(wav.getparams()[:3] == (1, 2, 16000), "Incorrect PCM")
                pcm = wav.readframes(wav.getnframes())
            start = now()
            result = query(proc, pcm)
            ms = round((now()-start)*1000, 2)
            n, err = edits(c["reference"], result)
            check(n == c["referenceWords"], "Changed denominator")
            alternate, = [other for other in clips if other["pair"] == c["pair"] and other["id"] != c["id"]]
            swapped = edits(alternate["reference"], result)[1]
            rows.append(dict(id=c["id"], pace=c["pace"], ms=ms, errors=err, words=n,
                             swapped=swapped, missing=not bool(result)))
        check(not query(proc, bytes(32000)), "Silence produced words")
        proc.stdin.write(bytes(4))
        proc.stdin.flush()
        check(proc.wait(timeout=8) == 0, "Worker did not exit")
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=5)
    times = sorted(r["ms"] for r in rows)
    totals = {key: sum(r[key] for r in rows) for key in ("errors","words","swapped","missing")}
    check(totals["words"] == 167, "Incomplete corpus")
    print(json.dumps(dict(setupMs=setup,p50=median(times),p95=times[math.ceil(.95*len(times))-1],
                          totals=totals,rows=rows)))
    check(totals["missing"] == 0 and totals["errors"] < totals["swapped"], "Missing or unaligned finals")


if __name__ == "__main__":
    check(os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted" and os.environ.get("RUNNER_OS") == "Windows",
          "Use a temporary hosted Windows machine")
    with tempfile.TemporaryDirectory(dir=os.environ["RUNNER_TEMP"]) as tmp:
        build(Path(tmp))
        measure(Path(tmp), Path(sys.argv[1]))
