"""Development-only endpoint control. No transcripts or audio in the report."""
from check import Path, check, edits, json, math, median, now, os, query, re, sp, struct, wave
import sys

# At 16 kHz mono s16 there are 32 bytes per ms. Padding takes no microphone
# time, but its full CPU cost counts. Rotate order to avoid favoring warm runs.
ARMS = [(0,0),(0,160),(80,160),(80,0)]
KEYS = ("words", "errors", "wrongFirst", "wrongLast", "missing", "exact")


def tokens(s):
    return re.findall(r"[^\W_]+(?:'[^\W_]+)*",s.lower().replace("’","'"))


def collect(rows):
    t = sorted(r["ms"] for r in rows)
    return dict({key:sum(r[key] for r in rows) for key in KEYS},
                p50=round(median(t),2),p95=t[math.ceil(.95*len(t))-1])


def main():
    env = os.environ
    check(env.get("RUNNER_ENVIRONMENT") == "github-hosted" and env["RUNNER_OS"] == "Windows", "Hosted only")
    tmp = Path(env["RUNNER_TEMP"])
    corpus = tmp/"prose-accents"
    manifest = json.loads((corpus/"manifest.json").read_text(encoding="utf-8"))
    clips = manifest["clips"]
    check(manifest.get("split") != "holdout" and len(clips) == len(set(c["id"] for c in clips)) == 16
          and sum(c["referenceWords"] for c in clips) == 167, "Use only the original development clips")
    out = Path(__file__).resolve().parents[2]/"windows/out"
    folder = tmp/"prose-parakeet-v3-int8"
    binary = out/"decoder/ProseDecoder.exe"
    proc = sp.Popen([binary,"--local-pcm"],cwd=folder,stdin=sp.PIPE,stdout=sp.PIPE)
    results = {a:[] for a in ARMS}
    try:
        check(proc.stdout.read(4) == struct.pack("<i", 0x50525331), "Decoder failed")
        check(not query(proc,bytes(32000)), "Silence produced words")
        for i,c in enumerate(clips):
            with wave.open(str(corpus/(c["id"]+".wav")),"rb") as stream:
                check(stream.getparams()[:3] == (1,2,16000), "Wrong signal format")
                pcm = stream.readframes(stream.getnframes())
            ref = tokens(c["reference"])
            check(len(ref) == c["referenceWords"],"Reference changed")
            for j in range(len(ARMS)):
                arm = ARMS[(i+j)%len(ARMS)]
                t = now()
                decoded = query(proc, bytes(32*arm[0])+pcm+bytes(32*arm[1]))
                ms = round(1000*(now()-t),2)
                got = tokens(decoded)
                n,e = edits(c["reference"],decoded)
                results[arm].append(dict(id=c["id"],pace=c["pace"],words=n,errors=e,ms=ms,
                    wrongFirst=ref[:1]!=got[:1],wrongLast=ref[-1:]!=got[-1:],missing=not got,exact=e==0))
        proc.stdin.write(bytes(4))
        proc.stdin.flush()
        check(proc.wait(timeout=10)==0,"Abnormal exit")
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=4)
    report = dict(source="EdAcc, Sanabria et al., https://doi.org/10.7488/ds/7914 CC BY-SA 4.0",
                  scope="Exploratory comparison on 16 development turns only. Leading/trailing zeroes in ms.",
                  commit=env["GITHUB_SHA"],arms=[])
    for (head,tail),rows in results.items():
        delta = [x["errors"]-b["errors"] for x,b in zip(rows,results[ARMS[0]])]
        metrics = dict(head=head,tail=tail,summary=collect(rows),faster=collect([r for r in rows if r["pace"]=="faster"]),
                       slower=collect([r for r in rows if r["pace"]=="slower"]),
                       improved=sum(d<0 for d in delta),worse=sum(d>0 for d in delta))
        print("Boundary test",json.dumps(metrics))
        report["arms"].append(dict(metrics,rows=rows))
    (out/"evidence/endpoint.json").write_text(json.dumps(report,indent=2)+"\n",encoding="utf-8")


if __name__ == "__main__":
    main()
