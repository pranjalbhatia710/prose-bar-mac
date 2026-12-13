"""Build a constant-rate video from time-stamped native app views on a hosted runner.

Keep the application pixels and their original wall-clock timing. No frame
generation or mocked transcripts. Only the surround and captions are added.
"""
import hashlib
import json
import math
import os
from pathlib import Path
import subprocess
import sys

import imageio_ffmpeg
from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageStat

TITLES = {
    "quick-receiver": "Start in a separate test editor",
    "quick-review": "Check the draft in Quick Review",
    "quick-copy": "Copy and hide returns to the editor",
    "quick-paste": "The editor pastes from the Windows clipboard",
    "quick-undo": "Undo restores the original selection’s text",
    "voice-target": "Start a local take in this field",
    "checked": "The two passes differ. Scripted approval follows.",
    "compare-live": "The live version stays read-only",
    "compare-final": "Back to the final transcript for approval",
    "check-negative": "The final transcript changed “can” to “can’t”",
    "see-live": "Compare the live words. Copy stays off.",
    "see-final": "Read the final wording before using it",
    "confirm-copy": "Release ⌘Return to copy and hide",
    "voice-speaking": "A synthetic voice supplies the audio",
    "voice-decoding": "Parakeet checks the full recording",
    "voice-review": "Read the transcript before inserting",
    "voice-approved": "Insert only after approval",
    "voice-undo": "Undo restores the original",
    "message-selection": "Select a sentence in a message",
    "message-target": "Keep the selection while you write",
    "message-typing": "The draft stays separate",
    "message-style": "F6 previews a shorter Message opening",
    "message-inserted": "Replace only the selected words",
    "message-undone": "Undo restores the original",
    "email-selection": "Switch to the email window",
    "email-target": "Select the same sentence",
    "email-typing": "Try the same draft here",
    "email-selection-changed": "Move the caret before applying",
    "email-refused": "The email stays untouched",
    "email-rebound": "Choose the destination again",
    "email-inserted": "Only the sentence changes",
    "email-style": "F6 previews the Email version",
    "email-undone": "Undo restores the email and the first draft",
    "idle": "Dictate in Prose Pad",
    "listening": "Watch the words arrive at the caret",
    "wrapped": "Keep talking as the line wraps",
    "stopping": "Finishing on this Mac",
    "inserted": "Inserted in the active field",
    "undo": "Undo restores the exact draft",
    "original": "One draft, two ways to write it",
    "messages": "Try the Messages style",
    "applied": "Apply only after review",
    "restored": "Undo brings every word back",
    "email": "Switch the same draft to Email",
    "deadline": "The deadline stays the same",
    "recovered": "Undo restores the exact original",
    "moved": "Change the selection before Stop",
    "refused": "Nothing overwrites the selection",
    "setup": "Choose a local speech model",
    "practice": "Practice without sending anything",
    "finish": "Choose direct dictation or review",
}


def font(win, size, bold=False):
    options = (["C:/Windows/Fonts/" + ("seguisb.ttf" if bold else "segoeui.ttf"),
                "C:/Windows/Fonts/arial.ttf"] if win else
               ["/System/Library/Fonts/HelveticaNeue.ttc", "/System/Library/Fonts/Helvetica.ttc",
                "/System/Library/Fonts/Supplemental/Arial.ttf"])
    for path in options:
        if not Path(path).is_file():
            continue
        try:
            normal = ImageFont.truetype(path, size)
            if not bold or win:
                return normal
            for i in range(16):
                try:
                    name = ImageFont.truetype(path, size, index=i)
                    if name.getname()[1].lower() in ("medium", "semibold", "bold"):
                        return name
                except OSError:
                    break
            return normal
        except OSError:
            continue
    raise RuntimeError("No local UI font")


def audit_suggestions(src, frames):
    """Check the exact native pixels of both complete single-line previews.

    The editor is fixed at 650 x 364 points for this one fixture. The draft
    initially occupies two lines. Never let any part of line two survive
    behind the replacement. Leave a separate strip for the moving signature.
    """
    results = {}
    for scene in ("messages", "email"):
        group = [entry for entry in frames if entry["scene"] == scene]
        if len(group) < 3:
            raise ValueError(f"{scene} did not animate")
        sentences, signatures = set(), set()
        for entry in group:
            file = src / entry["file"]
            if file.parent != src or file.suffix != ".png":
                raise ValueError("Unknown review image")
            with Image.open(file) as frame:
                scale = frame.width / 650
                if frame.height != round(364 * scale):
                    raise ValueError("Re-measure the native review fixture")
                def strip(top, bottom):
                    box = tuple(round(p * scale) for p in (28, top, 612, bottom))
                    return frame.crop(box).convert("RGB")
                sentence = strip(162,191)
                if max(ImageStat.Stat(sentence).stddev) < 12:
                    raise ValueError("Empty suggestion")
                sentences.add(hashlib.sha256(sentence.tobytes()).hexdigest())
                signature = strip(191,220).tobytes()
                # Allow the blue ink but never black/gray text in this band.
                # A left-over word on line two could otherwise hide here.
                if any(b < 157 and abs(r-b) < 32 for r,b in zip(signature[::3],signature[2::3])):
                    raise ValueError("Stray type underneath the moving signature")
                signatures.add(hashlib.sha256(signature).digest())
                if max(ImageStat.Stat(strip(220,263)).stddev) > 3:
                    raise ValueError("Unwanted words under the preview")
        results[scene] = dict(captures=len(group), textVariants=len(sentences),
                              signatureVariants=len(signatures), digest=next(iter(sentences)))
        print("Whole sentence check", scene, results[scene])
        if len(sentences) != 1 or len(signatures) < 3:
            raise ValueError("Only the signature should move during review")
    if results["messages"]["digest"] == results["email"]["digest"]:
        raise ValueError("Styles look identical")
    return results


def render(src, target):
    meta = json.loads((src / "frames.json").read_text(encoding="utf-8-sig"))
    frames = meta["frames"]
    if not meta["passed"] or len(frames) < 3 or not 1000 <= meta["elapsedMs"] <= 90000:
        raise ValueError("Incomplete recording")
    if any(b["ms"] < a["ms"] for a, b in zip(frames, frames[1:])):
        raise ValueError("Capture clock reversed")
    win = os.environ["RUNNER_OS"] == "Windows"
    pace = src.name == "pace"
    audit = audit_suggestions(src,frames) if src.name == "styles" or (pace and not win) else None
    if (pace or src.name == "passage") and not win:
        # Require physical glyphs on the second line of the actual Pad view
        # while listening, independently of the Swift layout assertions.
        seen = set()
        for entry in frames:
            if entry["scene"] != "wrapped":
                continue
            file = src / entry["file"]
            if file.parent != src or file.suffix != ".png":
                raise ValueError("Unexpected wrap fixture")
            with Image.open(file) as frame:
                factor = frame.width / 650
                second = frame.crop(tuple(round(x*factor) for x in (32,193,610,220))).convert("RGB")
                dark = sum(b < 142 and abs(b-r) < 30 for r,_,b in second.getdata())
                if dark > 36:
                    seen.add(hashlib.sha256(second.tobytes()).digest())
        if len(seen) < 2:
            raise ValueError("No visible live words on line two")
        print("Live multi-line capture passed",len(seen),"observed ink states")
    motion = {}
    if win and (src.name == "demo" or pace):
        if meta["sample"] != "i just wanted to let you know that i will send the revised drawings by noon on Tuesday":
            raise ValueError("Different input across the two platforms")
        for scene in (("voice-speaking", "email-style") if pace else ("message-style","email-style")):
            marks = set()
            for f in frames:
                if f["scene"] != scene:
                    continue
                file = src / f["file"]
                if file.parent != src or file.suffix != ".png":
                    raise ValueError("Unexpected native frame")
                with Image.open(file) as view:
                    marks.add(hashlib.sha256(view.crop((31,18,65,53)).tobytes()).digest())
            motion[scene] = len(marks)
            print("Windows signature states", scene, len(marks))
            if len(marks) < 3:
                raise ValueError("Missing native signature motion")
    passage = src.name == "passage"
    reading = src.name == "reading" or passage
    width, height = (1200, 1024) if win else (1440, 944)
    if src.name == "quick":
        width, height = 1200, 840
    if src.name == "compare":
        width, height = 1152, 650
    # A real resizable window can gain a few pixels when controls change.
    # Keep a fixed scale and preserve every pixel, including the edges.
    sizes = set()
    for file in {f["file"] for f in frames}:
        entry = src / file
        if entry.parent != src or entry.suffix != ".png":
            raise ValueError("Only app PNGs in this take")
        with Image.open(entry) as candidate:
            sizes.add(candidate.size)
    extent = max(w for w,h in sizes), max(h for w,h in sizes)
    if any(w < 0.75*extent[0] or h < 0.70*extent[1] for w,h in sizes):
        raise ValueError(f"Unexpected window resize {sorted(sizes)}")
    scale = min((width - (206 if win else 160)) / extent[0], (height - 248) / extent[1])
    ow, oh = round(extent[0] * scale), round(extent[1] * scale)
    left, top = (width - ow) // 2, (height - oh) // 2
    corner = 14 if win else 26
    # Fixed, subtle surround. All UI and its movement come from the app.
    paint = Image.new("RGB", (width, height))
    pen = ImageDraw.Draw(paint)
    for y in range(height):
        t = y / height
        pen.line((0, y, width, y), fill=(round(246-17*t), round(247-16*t), round(251-7*t)))
    shadow = Image.new("L", paint.size)
    ImageDraw.Draw(shadow).rounded_rectangle((left, top+14, left+ow, top+oh+14), corner, fill=66)
    paint.paste((18, 26, 64), (0, 0, width, height), shadow.filter(ImageFilter.GaussianBlur(31)))
    mask = Image.new("L", (ow*2,oh*2))
    ImageDraw.Draw(mask).rounded_rectangle((0,0,ow*2-1,oh*2-1), corner*2, fill=255)
    mask = mask.resize((ow,oh), Image.Resampling.LANCZOS)
    name = font(win,26,True)
    sub = font(win,22)
    caption = font(win,32,True)
    pen.text((left, top-48), "Prose   /   Windows" if win else "Prose   /   Mac", font=name, anchor="lm", fill="#182443")
    label = meta.get("label") or ("Scripted typing in Message and Email" if win else "On-device speech")
    pen.text((left+ow, top-48), label, font=sub, anchor="rm", fill="#435486")
    fps = 60
    total = math.ceil(fps * meta["elapsedMs"] / 1000)
    target.parent.mkdir(parents=True, exist_ok=True)
    ff = imageio_ffmpeg.get_ffmpeg_exe()
    audio = ["-an"]
    if reading or pace:
        start = meta["voiceStartMs"]
        voice_frames = 73561 if pace else 39119
        if not isinstance(start,int) or not 0 < start < meta["elapsedMs"] - voice_frames/16:
            raise ValueError("Missing PCM onset in native recording")
        source = Path(os.environ["RUNNER_TEMP"])/("Prose-pace.wav" if pace else "LibriSpeech-1272-135031-0018.wav")
        expected = ("cddf196aef59a82d875e4d84615f0fd0407f722ec332ee71641c2f41ab75b96b" if pace else
                    "43f9d0d754b72676c8066a2e5652d5cf951f4b97dbfbca87a4320e650de09f0d")
        if passage:
            voice_frames = 292640
            source = Path(os.environ["RUNNER_TEMP"])/"passages"/"book0.wav"
            expected = "f91fae94e75d6e831eede05bff930beab5300cfc484a806ea196df2d6f219e19"
            errors = int((src/"errors.txt").read_text())
            if errors < 0 or start + voice_frames/16 > meta["elapsedMs"]:
                raise ValueError("Invalid speech evidence")
        if hashlib.sha256(source.read_bytes()).hexdigest() != expected or source.stat().st_size != 44+2*voice_frames:
            raise ValueError("Unrecognized audio input")
        attribution = ("Synthetic voice • Piper, en_US-ljspeech-medium • 18 words in 4.60 seconds" if pace else
                       "LibriSpeech 1272-135031-0018, Panayotov et al. • CC BY 4.0 • openslr.org/12")
        if passage:
            attribution = "LibriSpeech 1272-128104-0009, Panayotov et al. • CC BY 4.0 • openslr.org/12"
        pen.text((width//2,height-24),attribution,font=font(win,16),anchor="mm",fill="#465574")
        audio = ["-i",str(source),"-map","0:v","-map","1:a",
                 "-af",f"adelay={start}:all=1,apad=whole_len={math.ceil(16000*total/fps)}",
                 "-c:a","aac","-b:a","96k","-metadata","comment="+attribution+" • WAV converted to AAC."]
    encode = [ff,"-nostdin","-v","error","-y","-f","rawvideo","-pix_fmt","rgb24",
              "-s",f"{width}x{height}","-r",str(fps),"-i","pipe:0",*audio,"-c:v","libx264",
              "-threads","2","-preset","veryfast","-crf","15","-pix_fmt","yuv420p",
              "-movflags","+faststart",str(target)]
    pointer, last = 0, -1
    unique = set()
    scenes = {}
    saved = set()
    measured = None
    if not win and (reading or pace):
        measured, stop = meta["latency"], meta["voiceStopMs"]
        if not 0 <= measured["finalMs"] <= measured["readyMs"] <= 8000:
            raise ValueError("Inconsistent Stop and ready timestamps")
        if not -2 < stop - start - voice_frames / 16 < 600:
            raise ValueError("Input missed the recording clock")
        if "insertionMs" in measured and measured["insertionMs"] < measured["readyMs"]:
            raise ValueError("App inserted a result before it was ready")
    with subprocess.Popen(encode,stdin=subprocess.PIPE) as job:
        for i in range(total):
            while pointer + 1 < len(frames) and frames[pointer+1]["ms"] <= i * 1000 / fps:
                pointer += 1
            if pointer != last:
                last = pointer
                frame = frames[pointer]
                path = src / frame["file"]
                if path.parent != src or path.suffix != ".png":
                    raise ValueError("Only app PNGs in this take")
                image = Image.open(path).convert("RGBA")
                unique.add(hashlib.sha256(path.read_bytes()).digest())
                if len(unique) <= 2 and max(ImageStat.Stat(image.convert("RGB")).stddev) < 1.2:
                    raise ValueError("Empty application capture")
                card = Image.new("RGB",extent,(255,255,255))
                card.paste(image,mask=image.getchannel("A"))
                out = paint.copy()
                out.paste(card.resize((ow,oh),Image.Resampling.LANCZOS),(left,top),mask)
                scene = frame["scene"]
                title = TITLES[scene]
                if pace:
                    title = {"idle":"One fast take, two writing styles",
                             "listening":"Listen to the same 18 words Prose hears",
                             "voice-speaking":"The same 18 words at 235 wpm",
                             "voice-review":"Check the transcript before changing it",
                             "email-style":"F6 keeps the deadline and trims the opening",
                             "voice-approved":"Ctrl+Enter applies the edit",
                             "voice-undo":"Undo restores both the field and the transcript",
                             "inserted":"Here’s what the recognizer returned",
                             "messages":"Preview a shorter message",
                             "email":"Try the same recording as an email",
                             "recovered":"Undo restores the full transcript"}.get(scene,title)
                if reading:
                    title = {"voice-speaking":"Listen to the original recording",
                             "listening":"Watch the live words arrive",
                             "inserted":"Check both negatives in the final text",
                             "voice-review":"Check both negatives in Review"}.get(scene,title)
                if passage:
                    title = {"idle":"One uninterrupted reading",
                             "listening":"Live words appear as the reader speaks",
                             "wrapped":"The transcript follows the voice across lines",
                             "stopping":"Checking the ending",
                             "checked":"Review before insertion. Scripted approval follows.",
                             "inserted":f"{errors} word {'error' if errors == 1 else 'errors'} against the 43-word reference",
                             "undo":"One Undo clears the full take"}.get(scene,title)
                if measured and scene not in ("idle","listening","wrapped","stopping"):
                    if "insertionMs" in measured:
                        badge = f"Stop to insertion   {measured['insertionMs']} ms"
                    else:
                        badge = f"Stop to review   {measured['readyMs']} ms"
                    ImageDraw.Draw(out).text((width//2,top-48),badge,font=sub,anchor="mm",fill="#213D9E")
                ImageDraw.Draw(out).text((width//2,top+oh+55),title,font=caption,
                                          fill="#1D2949",anchor="mm")
                if scene not in scenes:
                    scenes[scene] = i
                if (scene not in saved and scene in ("checked","inserted","applied","deadline","message-inserted","email-refused","email-style","finish","voice-review","voice-approved","quick-review","quick-paste")):
                    out.save(target.with_name(target.stem+"-"+scene+".png"))
                    saved.add(scene)
                raw = out.tobytes()
            if scene in ("messages", "email", "listening", "wrapped", "compare-live", "compare-final",
                         "check-negative", "see-live", "see-final") and scene not in saved:
                if i - scenes[scene] >= (110 if scene == "listening" else 14):
                    out.save(target.with_name(target.stem+"-"+scene+".png"))
                    saved.add(scene)
            job.stdin.write(raw)
        job.stdin.close()
        if job.wait() != 0:
            raise ValueError("Video encoder failed")
    if len(unique) < 3:
        raise ValueError("Recording did not change")
    subprocess.run([ff,"-nostdin","-v","error","-xerror","-i",str(target),"-f","null","-"], check=True)
    record = dict(commit=os.environ["GITHUB_SHA"], source=meta["source"], durationMs=meta["elapsedMs"],
                  captured=len(frames), distinct=len(unique), fps=fps, outputFrames=total, scenes=scenes,
                  nativeSizes=sorted(sizes), sha256=hashlib.sha256(target.read_bytes()).hexdigest())
    if audit:
        record["wholeSentences"] = audit
    if src.name == "compare":
        if not scenes["check-negative"] < scenes["see-live"] < scenes["see-final"] < scenes["confirm-copy"]:
            raise ValueError("Missing comparison or approval")
        if len(unique) < 8:
            raise ValueError("Only static views captured for the normal-motion comparison")
        record.update(input="Scripted transcript callbacks. No microphone or speech timing.",
                      output="Private test pasteboard")
    if measured:
        ready = scenes.get("checked", scenes.get("inserted"))
        latency = measured.get("insertionMs",measured["readyMs"])
        if ready is None or not -3 <= ready*1000/fps - stop - latency < 450:
            raise ValueError("Native result and filmed result disagree")
        record.update(voiceStopMs=stop, latency=measured, firstResultFrame=ready)
    if motion:
        record["signatureVariants"] = motion
    if passage:
        phase = meta["decoder"]
        if phase["samples"] != 292640 or min(phase["reusedWindows"],phase["uncachedWindows"]) < 1:
            raise ValueError("Missing completed work or tail in this recording")
        record.update(referenceErrors=errors,referenceWords=43,matchesFullReplay=True,
                      verifiedLastWord=True,decoder=phase)
    if reading or pace:
        import array
        sound = subprocess.check_output([ff,"-v","error","-i",str(target),"-map","0:a:0",
                                         "-ac","1","-ar","16000","-f","s16le","pipe:1"])
        samples = array.array("h",sound)
        heard = samples[start*16:start*16+voice_frames]
        if (abs(len(samples)/16-total*1000/fps) > 80 or len(heard) != voice_frames or
                any(max(map(abs,heard[i*voice_frames//3:(i+1)*voice_frames//3])) < 600 for i in range(3))):
            raise ValueError("Missing or truncated audio")
        record.update(audio=attribution,voiceStartMs=start,voiceSamples=voice_frames,audioSamples=len(samples),
                      sourceWavSha256=expected)
    print(json.dumps(record))
    target.with_suffix(".json").write_text(json.dumps(record,indent=2)+"\n",encoding="utf-8")


if __name__ == "__main__":
    if len(sys.argv) != 3 or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
        sys.exit("Use an isolated hosted runner with a capture directory and destination MP4.")
    render(Path(sys.argv[1]),Path(sys.argv[2]))
