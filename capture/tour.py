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
from install_checks import RECEIPTS, verify

FF = imageio_ffmpeg.get_ffmpeg_exe()
ROOT = Path("bundle")
SHA = os.environ.get("PROSE_TESTED_SHA",os.environ["GITHUB_SHA"])
OUT = ROOT / "Prose-tour.mp4"
SOURCES = {
    "reading": ("LibriSpeech-1272-135031-0018.wav",39119,
                "43f9d0d754b72676c8066a2e5652d5cf951f4b97dbfbca87a4320e650de09f0d"),
    "pace": ("Prose-pace.wav",73561,
             "cddf196aef59a82d875e4d84615f0fd0407f722ec332ee71641c2f41ab75b96b"),
}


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
        verify(ROOT, SHA)
        require(read("Ports.json")["checksPassed"], "Held-out reports")
    clips = {}
    for name in ("styles","speech","reading","pace","setup","Windows","Windows-Speech",
                 "Windows-Pace","Windows-Reading","Windows-Quick"):
        title = "Prose-" + name
        report = read(title+".json")
        require(report["fps"] == 60 and report["distinct"] >= 3 and report["outputFrames"] > 60, title)
        require(preview or report["commit"] == SHA, "Stale footage " + title)
        require(digest(ROOT/(title+".mp4")) == report["sha256"], "Video checksum " + title)
        clips[name] = report
    for name, (file, samples, sha) in SOURCES.items():
        require(digest(ROOT/file) == sha, "Unknown source " + name)
        for platform in (name, "Windows-"+name.capitalize()):
            require(clips[platform]["sourceWavSha256"] == sha and
                    clips[platform]["voiceSamples"] == samples, "Different audio in " + platform)
    if not negative:
        for case in ("styles","pace"):
            for style in ("messages","email"):
                stage = clips[case]["wholeSentences"][style]
                require(stage["textVariants"] == 1 and stage["signatureVariants"] >= 3, "Native text changed")
    if not preview:
        require(all(clips["Windows"]["signatureVariants"][key] >= 3
                    for key in ("message-style","email-style")), "Missing Windows motion")
        require(all(clips["Windows-Pace"]["signatureVariants"][key] >= 3
                    for key in ("voice-speaking","email-style")), "Missing Windows speech motion")
        report = read("Speech-Results.json")
        require(report["commit"] == SHA and all(digest(ROOT/name) == report["sha256"][name]
                for name in ("edacc-0.json","edacc-1.json","speed.json","precision.json")),
                "Inconsistent speech measurements")
    frames = {"mac":inspect(ROOT,"Prose-styles",negative=negative),
              "macPace":inspect(ROOT,"Prose-pace"),
              "windowsPace":inspect(ROOT,"Prose-Windows-Pace"),
              "windows":inspect(ROOT,"Prose-Windows")}
    return clips, frames


def alignment(source, decoded, at):
    """Correlation of 10 ms power envelopes at the stated time, without fitting a shift."""
    def profile(samples, step):
        levels = [sum(s*s for s in samples[i:i+step])**0.5 for i in range(0,len(samples)-step+1,step)]
        mean = sum(levels) / len(levels)
        return [e-mean for e in levels]
    reference = profile(source,160)
    def corr(first):
        actual = profile(decoded[first:first+len(source)*3],480)
        require(len(reference) == len(actual), "Audio truncated")
        return sum(x*y for x,y in zip(reference,actual))/max(1,(sum(x*x for x in reference)*sum(y*y for y in actual))**0.5)
    aligned, delayed = corr(at), corr(at+12000)
    print("Envelope correlation, on time vs 250 ms late",round(aligned,4),round(delayed,4),flush=True)
    require(aligned >= 0.94 and aligned-delayed >= 0.2, "Audio does not match the timed source")
    return dict(onTime=round(aligned,4),late250ms=round(delayed,4))


def frame_digests(file):
    out = subprocess.check_output([FF,"-v","error","-xerror","-i",str(file),"-map","0:v",
                                   "-fps_mode","passthrough","-f","framehash","pipe:1"],timeout=120)
    return [line.rsplit(b",",1)[1].strip() for line in out.splitlines() if line and not line.startswith(b"#")]


def make(clips, frames, *, mac_only=False):
    sequence = [("pace","Mac • 235 wpm, one take in Messages and Email"),
                ("reading","Mac • Dictation and Undo"),
                ("Windows-Reading","Windows • The same recording in Review"),
                ("Windows-Pace","Windows • F8 to Review and F6 to edit"),
                ("Windows-Quick","Windows • Copy, return, paste and Undo")]
    if mac_only:
        sequence = [("passage","Mac • 18 seconds of continuous speech"),sequence[0],sequence[1]]
    args = [FF,"-y","-nostdin","-v","error","-filter_complex_threads","2"]
    metadata = [";FFMETADATA1", "title=Prose Bar • Mac and Windows",
                "comment=Scripted app captures. Piper en_US-ljspeech-medium synthetic input. LibriSpeech 1272-135031-0018, Panayotov et al. CC BY 4.0, openslr.org/12. WAV converted to AAC."]
    blocks, chapters, references = [], [], []
    if mac_only:
        metadata[1] = "title=Prose Bar • Dictation on Mac"
        metadata[2] = metadata[2].replace("1272-135031-0018", "1272-128104-0009 and 1272-135031-0018")
    elapsed = 0
    for i, (name, title) in enumerate(sequence):
        clip = clips[name]
        length = clip["outputFrames"]
        samples = length*800
        args.extend(["-i",str(ROOT/("Prose-"+name+".mp4"))])
        if not mac_only:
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
    if not mac_only:
        blocks.append("".join(references)+f"concat=n={len(sequence)}:v=1:a=1[v][a]")
        args.extend(["-f","ffmetadata","-i",str(text),"-filter_complex",";".join(blocks),
                     "-map","[v]","-map","[a]","-map_chapters",str(len(sequence)),"-map_metadata",str(len(sequence)),
                     "-fps_mode","cfr","-r","60","-c:v","libx264","-threads","3","-crf","12","-preset","veryfast",
                     "-pix_fmt","yuv420p","-c:a","aac","-b:a","112k","-movflags","+faststart",str(OUT)])
    if mac_only:
        # All Mac clips already use the same size, H.264 profile and rate.
        # Copy the video packets. Re-encoding the cut shifted dark pixels on
        # a single frame of the email preview in the first assembly.
        index = ROOT/"mac.ffconcat"
        entries = ["ffconcat version 1.0"]
        for c in chapters:
            entries.extend([f"file Prose-{c['clip']}.mp4",f"duration {c['frames']/60:.9f}"])
        index.write_text("\n".join(entries)+"\n",encoding="ascii")
        require(len(blocks) == len(sequence) == 3,"Expected three audible Mac clips")
        blocks.append("[a0][a1][a2]concat=n=3:v=0:a=1[a]")
        args.extend(["-f","concat","-safe","1","-i",str(index),"-f","ffmetadata","-i",str(text),
                     "-filter_complex",";".join(blocks),"-map","3:v","-map","[a]","-map_chapters","4",
                     "-map_metadata","4","-c:v","copy","-c:a","aac","-b:a","112k","-movflags","+faststart",str(OUT)])
    subprocess.run(args, check=True,timeout=220)
    if mac_only:
        expected = [d for c in chapters for d in frame_digests(ROOT/("Prose-"+c["clip"]+".mp4"))]
        require(len(expected) == elapsed and frame_digests(OUT) == expected, "Tour pixels changed")
        frames["identicalDecodedFrames"] = elapsed
        print("All decoded source and tour frames match",elapsed,flush=True)
    # Decode every frame, count the stream from framehash records, and require
    # a copy of each pinned waveform at both native onset timestamps.
    video = subprocess.check_output([FF,"-v","error","-xerror","-i",str(OUT),"-map","0:v",
                                    "-vf","scale=144:102","-f","framehash","pipe:1"],timeout=90)
    count = sum(bool(row) and not row.startswith(b"#") for row in video.splitlines())
    require(count == elapsed, f"Expected {elapsed} frames, decoded {count}")
    frames["tour"] = {c["clip"]: inspect(ROOT,"Prose-"+c["clip"],tour=OUT,offset=c["firstFrame"],native_canvas=mac_only)
                      for c in chapters} if clips["styles"].get("wholeSentences") else {}
    audio = array.array("h",subprocess.check_output([FF,"-v","error","-xerror","-i",str(OUT),"-map","0:a",
                                         "-ac","1","-ar","48000","-f","s16le","pipe:1"],timeout=45))
    require(abs(len(audio)-elapsed*800) <= 1100,"Duration mismatch")
    for chapter in chapters:
        item = clips[chapter["clip"]]
        if "audio" in item:
            start = chapter["firstFrame"]*800 + item["voiceStartMs"]*48
            file, samples, _ = SOURCES[chapter["clip"].split("-")[-1].lower()]
            source = array.array("h",(ROOT/file).read_bytes()[44:])
            require(len(source)==samples, "WAV length")
            chapter["audioCheck"] = alignment(source, audio, start)
    result = dict(commit=SHA, source="Timestamped native views. Scripted actions and identical prerecorded inputs on both platforms.",
                  credit=[clips[key]["audio"] for key in SOURCES], fps=60, frames=count, seconds=round(count/60,3),
                  chapters=chapters, sha256=digest(OUT), decodedReviewChecks=frames)
    if mac_only:
        result["source"] = "Scripted Mac app captures at original speed with prerecorded inputs. No microphone."
        result["assemblyCommit"] = os.environ["GITHUB_SHA"]
        for chapter in chapters:
            chapter["measuredMs"] = clips[chapter["clip"]]["latency"]
    print(json.dumps(result))
    OUT.with_suffix(".json").write_text(json.dumps(result,indent=2)+"\n",encoding="utf-8")


def bundle():
    names = ["build-commit.txt","speed.json","precision.json","Speech-Results.json","edacc-0.json","edacc-1.json",
             "holdout-0.json","holdout-1.json","Holdout-Results.json","Windows-Checks.zip","Ports.json"]
    names.extend(RECEIPTS + ["resume.txt", "Prose-Bar.dmg.sha256"])
    names.extend(p.name for p in sorted(ROOT.glob("Prose-*.json")))
    with zipfile.ZipFile(ROOT/"Prose-Checks.zip","w",compression=zipfile.ZIP_DEFLATED) as archive:
        for name in names:
            archive.write(ROOT/name, name)
    with zipfile.ZipFile(ROOT/"Prose-Checks.zip") as archive:
        require(archive.testzip() is None and set(archive.namelist()) == set(names), "Evidence archive")
    names = ["Prose-Bar.dmg","Prose-Windows-Lab.zip","Prose-Checks.zip"]
    names.extend(spec[0] for spec in SOURCES.values())
    names.extend(p.name for p in sorted(ROOT.glob("Prose-*.mp4")))
    (ROOT/"SHA256SUMS").write_text("".join(digest(ROOT/name)+"  "+name+"\n" for name in names))


if __name__ == "__main__":
    require(os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted","Hosted run only")
    mode = sys.argv[1]
    require(mode in ("negative","preview","release"), "Unknown operation")
    make(*check(mode=="negative",mode!="release"))
    if mode == "release":
        bundle()
