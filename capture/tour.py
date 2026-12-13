"""Verify both application packages and cut together original-speed captures."""
import array
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import zipfile

import imageio_ffmpeg

from audit_frames import inspect

FF = imageio_ffmpeg.get_ffmpeg_exe()
ROOT = Path("bundle")
SHA = os.environ["GITHUB_SHA"]
OUT = ROOT / "Prose-tour.mp4"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def read(name):
    return json.loads((ROOT / name).read_bytes())


def check(negative, preview):
    mac = (ROOT / "build-commit.txt").read_text().strip()
    with zipfile.ZipFile(ROOT / "Windows-Checks.zip") as data:
        win = data.read("source.txt").decode("utf-8-sig").strip()
        checks = json.loads(data.read("results.json"))
        quick = json.loads(data.read("quick.json"))
        require(checks["passed"] and checks["styleChecked"] and checks["windows"] == 3, "Windows checks")
        require(quick["passed"] and quick["clipboard"]["status"] == "passed", "Cross-process clipboard")
        require(all(quick["clipboard"][k] for k in ("copied","returned","pasted","undone","cleared")),
                "Cross-process clipboard steps")
    if not preview:
        require(mac == win == SHA, "Only a single source revision can ship")
        require(digest(ROOT/"Prose-Bar.dmg") == (ROOT/"Prose-Bar.dmg.sha256").read_text().split()[0],
                "DMG checksum")
        with zipfile.ZipFile(ROOT/"Prose-Windows-Lab.zip") as winzip:
            require(winzip.testzip() is None and "ProseWindows.exe" in winzip.namelist()
                    and "decoder/ProseDecoder.exe" in winzip.namelist(), "Windows payload")
        require(read("Ports.json")["checksPassed"], "Held-out reports")
    clips = {}
    for name in ("styles","speech","reading","setup","Windows","Windows-Speech","Windows-Reading","Windows-Quick"):
        title = "Prose-" + name
        report = read(title+".json")
        require(report["fps"] == 60 and report["distinct"] >= 3 and report["outputFrames"] > 60, title)
        require(preview or report["commit"] == SHA, "Stale footage " + title)
        require(digest(ROOT/(title+".mp4")) == report["sha256"], "Video checksum " + title)
        clips[name] = report
    if not negative:
        for style in ("messages","email"):
            stage = clips["styles"]["wholeSentences"][style]
            require(stage["textVariants"] == 1 and stage["signatureVariants"] >= 3, "Native text changed")
    if not preview:
        require(all(clips["Windows"]["signatureVariants"][key] >= 3
                    for key in ("message-style","email-style")), "Missing Windows motion")
        report = read("Speech-Results.json")
        require(report["commit"] == SHA and all(digest(ROOT/name) == report["sha256"][name]
                for name in ("edacc-0.json","edacc-1.json","speed.json","precision.json")),
                "Inconsistent speech measurements")
    frames = {"mac":inspect(ROOT,"Prose-styles",negative=negative),
              "windows":inspect(ROOT,"Prose-Windows")}
    return clips, frames


def make(clips, frames):
    sequence = [("styles","Mac • One draft in Messages and Email"),
                ("reading","Mac • Dictation and Undo"),
                ("Windows-Reading","Windows • The same recording in Review"),
                ("Windows-Quick","Windows • Copy, return, paste and Undo")]
    args = [FF,"-y","-nostdin","-v","error","-filter_complex_threads","2"]
    metadata = [";FFMETADATA1", "title=Prose Bar • Mac and Windows",
                "comment=Real-time scripted app captures. LibriSpeech 1272-135031-0018, Panayotov et al. CC BY 4.0, openslr.org/12. WAV converted to AAC."]
    blocks, chapters, references = [], [], []
    elapsed = 0
    for i, (name, title) in enumerate(sequence):
        clip = clips[name]
        length = clip["outputFrames"]
        samples = length*800
        args.extend(["-i",str(ROOT/("Prose-"+name+".mp4"))])
        # Keep the original pixels at 1:1. Clone the outermost background
        # pixels to extend the surround without cropping the native controls.
        blocks.append(f"[{i}:v]pad=1440:1024:(ow-iw)/2:(oh-ih)/2,"
                      + ("fillborders=left=120:right=120:top=92:bottom=92:mode=smear," if name=="Windows-Quick"
                         else "fillborders=left=120:right=120:mode=smear," if name.startswith("Windows")
                         else "fillborders=top=40:bottom=40:mode=smear,")
                      + f"setsar=1,setpts=PTS-STARTPTS[v{i}]")
        audio = (f"[{i}:a]aresample=48000,aformat=sample_fmts=fltp:channel_layouts=mono,"
                 f"apad=whole_len={samples}," if "audio" in clip else "anullsrc=r=48000:cl=mono,")
        blocks.append(audio+f"atrim=end_sample={samples},asetpts=PTS-STARTPTS[a{i}]")
        references.append(f"[v{i}][a{i}]")
        chapters.append(dict(clip=name, title=title, firstFrame=elapsed, frames=length,
                             offset=round(elapsed/60,3), sha256=clip["sha256"]))
        metadata.extend(["[CHAPTER]", "TIMEBASE=1/60", f"START={elapsed}", f"END={elapsed+length}", "title="+title])
        elapsed += length
    text = ROOT/"markers.txt"
    text.write_text("\n".join(metadata)+"\n",encoding="utf-8")
    blocks.append("".join(references)+f"concat=n={len(sequence)}:v=1:a=1[v][a]")
    args.extend(["-f","ffmetadata","-i",str(text),"-filter_complex",";".join(blocks),
                 "-map","[v]","-map","[a]","-map_chapters",str(len(sequence)),"-map_metadata",str(len(sequence)),
                 "-fps_mode","cfr","-r","60","-c:v","libx264","-threads","3","-crf","12","-preset","veryfast",
                 "-pix_fmt","yuv420p","-c:a","aac","-b:a","112k","-movflags","+faststart",str(OUT)])
    subprocess.run(args, check=True,timeout=220)
    # Decode every frame, count the stream from framehash records, and require
    # an audible copy of the public reading at BOTH native onset timestamps.
    video = subprocess.check_output([FF,"-v","error","-xerror","-i",str(OUT),"-map","0:v",
                                    "-vf","scale=144:102","-f","framehash","pipe:1"],timeout=90)
    count = sum(bool(row) and not row.startswith(b"#") for row in video.splitlines())
    require(count == elapsed, f"Expected {elapsed} frames, decoded {count}")
    frames["tour"] = {c["clip"]: inspect(ROOT,"Prose-"+c["clip"],tour=OUT,offset=c["firstFrame"])
                      for c in chapters} if clips["styles"].get("wholeSentences") else {}
    audio = array.array("h",subprocess.check_output([FF,"-v","error","-xerror","-i",str(OUT),"-map","0:a",
                                         "-ac","1","-ar","48000","-f","s16le","pipe:1"],timeout=45))
    require(abs(len(audio)-elapsed*800) <= 1100,"Duration mismatch")
    for chapter in chapters:
        item = clips[chapter["clip"]]
        if "audio" in item:
            start = chapter["firstFrame"]*800 + item["voiceStartMs"]*48
            require(max(map(abs,audio[start:start+2445*48])) > 600,"Silent reading")
    result = dict(commit=SHA, source="Timestamped native views, scripted actions, two presentations of a public recorded voice.",
                  credit=clips["reading"]["audio"], fps=60, frames=count, seconds=round(count/60,3),
                  chapters=chapters, sha256=digest(OUT), decodedReviewChecks=frames)
    print(json.dumps(result))
    OUT.with_suffix(".json").write_text(json.dumps(result,indent=2)+"\n",encoding="utf-8")


def bundle():
    names = ["build-commit.txt","speed.json","precision.json","Speech-Results.json","edacc-0.json","edacc-1.json",
             "holdout-0.json","holdout-1.json","Holdout-Results.json","Windows-Checks.zip","Ports.json"]
    names.extend(p.name for p in sorted(ROOT.glob("Prose-*.json")))
    with zipfile.ZipFile(ROOT/"Prose-Checks.zip","w",compression=zipfile.ZIP_DEFLATED) as archive:
        for name in names:
            archive.write(ROOT/name, name)
    with zipfile.ZipFile(ROOT/"Prose-Checks.zip") as archive:
        require(archive.testzip() is None and set(archive.namelist()) == set(names), "Evidence archive")
    names = ["Prose-Bar.dmg","Prose-Windows-Lab.zip","Prose-Checks.zip"]
    names.extend(p.name for p in sorted(ROOT.glob("Prose-*.mp4")))
    (ROOT/"SHA256SUMS").write_text("".join(digest(ROOT/name)+"  "+name+"\n" for name in names))


if __name__ == "__main__":
    require(os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted","Hosted run only")
    mode = sys.argv[1]
    require(mode in ("negative","preview","release"), "Unknown operation")
    make(*check(mode=="negative",mode!="release"))
    if mode == "release":
        bundle()
