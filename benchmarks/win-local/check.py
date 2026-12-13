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


NOTICES = {
    "sherpa-onnx-LICENSE.txt": ("k2-fsa/sherpa-onnx/4d40f91e0ddedf4bc7937aee5a2ca5862785a745/LICENSE",
                                 "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"),
    "onnxruntime-LICENSE.txt": ("microsoft/onnxruntime/v1.28.2/LICENSE",
                                  "2f07c72751aed99790b8a4869cf2311df85a860b22ded05fa22803587a48922c"),
    "onnxruntime-NOTICES.txt": ("microsoft/onnxruntime/v1.28.2/ThirdPartyNotices.txt",
                                  "0e07b95f3a8d6230037707c5c4a2b554d12c4cb67369669ac255635528ffcee2"),
}


def build(folder, bundle=False):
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
    if bundle:
        for name, (path, digest) in NOTICES.items():
            with urllib.request.urlopen("https://raw.githubusercontent.com/"+path, timeout=20) as link:
                payload = link.read(1500000)
            check(sha256(payload).hexdigest() == digest, "Wrong license file")
            (folder/name).write_bytes(payload)
        (folder / "Sources.txt").write_text(
            "sherpa-onnx 2.0.4 (Apache-2.0) by the sherpa-onnx contributors.\n"
            "https://github.com/k2-fsa/sherpa-onnx\n"
            "ONNX Runtime (MIT) by Microsoft and contributors.\n"
            "https://github.com/microsoft/onnxruntime\n"
            "Optional weights (CC BY 4.0, downloaded separately) from NVIDIA, Parakeet TDT 0.6B v3.\n"
            "https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3\n"
            "Converted to ONNX, INT8 by csukuangfj, revision "+REVISION+".\n"
            "https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8\n"
            "https://creativecommons.org/licenses/by/4.0/\n", encoding="utf-8")
        return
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


def measure(folder, corpus, worker=None, report=None, lead_ms=0):
    data = json.loads((corpus / "manifest.json").read_text())
    clips = data["clips"]
    holdout = data.get("split") == "holdout"
    check(not lead_ms or (not holdout and lead_ms == 80), "Context trial needs the development split")
    check(holdout == (report is not None), "Unexpected split for this check")
    if holdout:
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
        from holdout_check import validate_manifest
        validate_manifest(data)
    check(len(clips) == len(set(c["id"] for c in clips)) == (24 if holdout else 16), "Wrong speech split")
    start = now()
    exe = worker or (folder/"ProseDecoder.exe")
    proc = sp.Popen([exe, "--local-pcm"], cwd=folder, stdin=sp.PIPE, stdout=sp.PIPE)
    try:
        check(proc.stdout.read(4) == struct.pack("<i", 0x50525331), "No ready marker")
        setup = round((now()-start)*1000)
        rows = []
        for i, c in enumerate(clips):
            with wave.open(str(corpus / (c["id"]+".wav")), "rb") as wav:
                check(wav.getparams()[:3] == (1, 2, 16000), "Incorrect PCM")
                pcm = wav.readframes(wav.getnframes())
            start = now()
            result = query(proc, bytes(lead_ms * 32) + pcm if lead_ms else pcm)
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
    check(totals["words"] == (247 if holdout else 167), "Incomplete corpus")
    check(all(not r["missing"] or r["errors"] == r["words"] for r in rows), "Missing take not scored")
    record = dict(setupMs=setup,p50=median(times),p95=times[math.ceil(.95*len(times))-1],
                  totals=totals,rows=rows,commit=os.environ["GITHUB_SHA"],run=os.environ["GITHUB_RUN_ID"],
                  source="EdAcc, Sanabria et al., https://doi.org/10.7488/ds/7914 CC BY-SA 4.0",
                  split="holdout" if holdout else "development",engine="Parakeet TDT v3 INT8",
                  exact=sum(r["errors"] == 0 for r in rows),decoderSha256=sha256(exe.read_bytes()).hexdigest(),
                  scope="Whole PCM clip to words through the packaged CPU worker. No mic, UI or insertion time.")
    if report:
        for name in ("faster","slower","withoutFlaggedReference"):
            group = [r for r in rows if (r["id"] != "edacc_01_00648" if name == "withoutFlaggedReference" else r["pace"] == name)]
            record[name] = {key:sum(r[key] for r in group) for key in ("errors","words","missing")}
        report.write_text(json.dumps(record,indent=2)+"\n")
    print(json.dumps(record))
    check(totals["missing"] == 0 and totals["errors"] < totals["swapped"], "Missing or unaligned finals")
    return record


def compare_paths(folder, corpus):
    """Same pinned model and audio. Only disposable workers see different search paths."""
    csc = Path(os.environ["WINDIR"]) / "Microsoft.NET/Framework64/v4.0.30319/csc.exe"
    source = Path(__file__).resolve().with_name("ProseDecoder.cs").read_text(encoding="utf-8")
    pattern = r'cfg\.DecodingMethod = "(greedy_search|modified_beam_search)";(?:\s*cfg\.MaxActivePaths = \d+;)?'
    check(len(re.findall(pattern, source)) == 1, "Expected one search setting")
    workers = {}
    for n in [1,2,4]:
        rule = ('cfg.DecodingMethod = "greedy_search";' if n == 1 else
                f'cfg.DecodingMethod = "modified_beam_search"; cfg.MaxActivePaths = {n};')
        variant = folder / ("Path" + str(n) + ".cs")
        variant.write_text(re.sub(pattern, rule, source), encoding="utf-8")
        exe = variant.with_suffix(".exe")
        sp.run([csc, "/nologo", "/target:exe", "/platform:x64", "/warnaserror+", "/optimize+",
                "/reference:sherpa-onnx.dll", "/out:" + exe.name, variant], cwd=folder, check=True)
        workers[n] = exe
    baseline = None
    for n, lead in ((1,0),(2,80),(4,0),(4,80),(2,0),(1,80),(1,0)):
        score = measure(folder, corpus, workers[n], lead_ms=lead)
        rows = score["rows"]
        if baseline is None:
            baseline = rows
        check([r["id"] for r in rows] == [r["id"] for r in baseline], "Unpaired turns")
        delta = [r["errors"]-b["errors"] for r,b in zip(rows,baseline)]
        print("SEARCH", json.dumps(dict(paths=n, left=lead, p50=round(score["p50"]), p95=round(score["p95"]),
              errors=score["totals"]["errors"], swapped=score["totals"]["swapped"], exact=score["exact"],
              improved=sum(d < 0 for d in delta), worse=sum(d > 0 for d in delta),
              faster=sum(r["errors"] for r in rows if r["pace"] == "faster"))), flush=True)


def compare_threads(folder, corpus):
    """Only the throwaway copies differ. Never apply a runtime environment override."""
    csc = Path(os.environ["WINDIR"]) / "Microsoft.NET/Framework64/v4.0.30319/csc.exe"
    source = Path(__file__).resolve().with_name("ProseDecoder.cs").read_text(encoding="utf-8")
    pattern = r"cfg\.ModelConfig\.NumThreads = Math\.Max\(1, Math\.Min\(\d+, Environment\.ProcessorCount\)\);"
    check(len(re.findall(pattern, source)) == 1, "Expected one decoder CPU setting")
    workers = {}
    for n in range(1, 5):
        altered = re.sub(pattern, f"cfg.ModelConfig.NumThreads = {n};", source)
        variant = folder / ("Trial" + str(n) + ".cs")
        variant.write_text(altered, encoding="utf-8")
        exe = variant.with_suffix(".exe")
        sp.run([csc, "/nologo", "/target:exe", "/platform:x64", "/warnaserror+", "/optimize+",
                "/reference:sherpa-onnx.dll", "/out:" + exe.name, variant], cwd=folder, check=True)
        workers[n] = exe
    print("PROCESSORS", os.cpu_count())
    for n in [4, 1, 3, 2, 2, 3, 1, 4]:
        record = measure(folder, corpus, workers[n])
        print("THREADS", n, json.dumps(dict(setup=record["setupMs"],
               p50=round(record["p50"]), p95=round(record["p95"]),
               errors=record["totals"]["errors"], exact=record["exact"])), flush=True)


if __name__ == "__main__":
    check(os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted" and os.environ.get("RUNNER_OS") == "Windows",
          "Use a temporary hosted Windows machine")
    if len(sys.argv) == 3 and sys.argv[1] == "--holdout":
        root = Path(os.environ["RUNNER_TEMP"])
        package = Path(__file__).resolve().parents[2]/"windows/out"
        check(Path(sys.argv[2]).resolve() == (root/"edacc-holdout").resolve(), "Not the disposable corpus")
        measure(root/"prose-parakeet-v3-int8", Path(sys.argv[2]), package/"decoder/ProseDecoder.exe",
                package/"evidence/heldout-windows.json")
        sys.exit(0)
    if len(sys.argv) == 3 and sys.argv[1] == "--package":
        dest = Path(sys.argv[2])
        check(dest.resolve() == Path(__file__).resolve().parents[2]/"windows/out/decoder",
              "Use the Windows build output")
        dest.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=os.environ["RUNNER_TEMP"]) as tmp:
            build(Path(tmp), bundle=True)
            for f in Path(tmp).iterdir():
                (dest/f.name).write_bytes(f.read_bytes())
        sys.exit(0)
    with tempfile.TemporaryDirectory(dir=os.environ["RUNNER_TEMP"]) as tmp:
        build(Path(tmp))
        if len(sys.argv) == 3 and sys.argv[2] == "--compare-threads":
            compare_threads(Path(tmp), Path(sys.argv[1]))
        elif len(sys.argv) == 3 and sys.argv[2] == "--compare-paths":
            compare_paths(Path(tmp), Path(sys.argv[1]))
        else:
            measure(Path(tmp), Path(sys.argv[1]))
