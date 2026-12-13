"""Measure visible word changes in the encoded, fixed-layout review fixtures."""
import hashlib
import json
from pathlib import Path
import subprocess

import imageio_ffmpeg


def inspect(folder, stem, *, negative=False, tour=None, offset=0, native_canvas=False):
    windows = stem == "Prose-Windows"
    report = json.loads((folder / (stem + ".json")).read_bytes())
    path = folder / (stem + ".mp4")
    if hashlib.sha256(path.read_bytes()).hexdigest() != report["sha256"]:
        raise ValueError("Video and manifest disagree")
    if stem == "Prose-Windows-Quick":
        box = (776,60,170,302)
        segments = {"quick-review":"quick-copy"}
    elif stem == "Prose-Windows-Pace":
        box = (794,55,166,654)
        segments = {"email-style":"voice-approved"}
    elif stem == "Prose-Windows-Reading":
        box = (794,55,166,654)
        segments = {"voice-review":"voice-approved"}
    elif stem in ("Prose-reading","Prose-passage"):
        box = (1140,258 if stem == "Prose-passage" else 54,146,434)
        segments = {"inserted":"undo"}
    elif windows:
        # Exclude borders, caret and scrollbar. Review is a single line.
        box = (794, 55, 166, 654)
        segments = {"message-style": "message-inserted", "email-style": "email-inserted"}
    else:
        # Entire sentence, including the final punctuation. Slashes are below.
        box = (1140, 54, 146, 434)
        segments = {"messages": "applied", "email": "deadline"}
    ff = imageio_ffmpeg.get_ffmpeg_exe()
    args = [ff, "-v", "error", "-xerror", "-i", str(path), "-an", "-vf",
            "format=gray,crop=" + ":".join(map(str, box)), "-pix_fmt", "gray",
            "-f", "rawvideo", "pipe:1"]
    raw = subprocess.check_output(args, timeout=90)
    stride = box[0]*box[1]
    if len(raw) != report["outputFrames"] * stride:
        raise ValueError("Wrong frame count in " + stem)
    finished = raw
    if tour:
        # Compare the actual re-encoded cut with the independently decoded
        # source, including the first frame after each chapter boundary.
        x = 120 if stem.startswith("Prose-Windows") else 0
        y = (92 if stem.endswith("Quick") else 0) if x else (0 if native_canvas else 40)
        w,h,left,top = box
        crop = (f"trim=start_frame={offset}:end_frame={offset+report['outputFrames']},"
                f"format=gray,crop={w}:{h}:{left+x}:{top+y}")
        finished = subprocess.check_output([ff, "-v", "error", "-xerror", "-i", str(tour),
                         "-an", "-vf", crop, "-fps_mode","passthrough","-pix_fmt","gray",
                         "-f","rawvideo","pipe:1"],timeout=100)
        if len(finished) != len(raw):
            raise ValueError("Chapter dropped a frame in " + stem)
    # Classify dark glyphs to tolerate minor H.264 quantization differences.
    mask = bytes(int(x < 132) for x in range(256))
    def glyphs(index, stream):
        return stream[stride*index:stride*(index+1)].translate(mask)
    result = {}
    for scene, end in segments.items():
        a = report["scenes"][scene]
        b = report["scenes"][end]
        if b - a < 35:
            raise ValueError("Missing reading pause for " + scene)
        reference = glyphs(b-2,raw)
        pixels = reference.count(1)
        if stem == "Prose-passage":
            # The full editor is in the crop. Check the lower rows separately
            # so a one-line render cannot masquerade as the complete reading.
            lower = reference[box[0]*120:]
            if lower.count(1) < 800:
                raise ValueError("No lower lines in the uncut passage")
            lower_target = int.from_bytes(lower, "little")
            if any((int.from_bytes(glyphs(i,finished)[box[0]*120:],"little") ^ lower_target).bit_count()
                   > max(240, round(0.03*lower.count(1))) for i in range(a,b)):
                raise ValueError("The end changed after insertion")
        if pixels < 800:
            raise ValueError("Empty text strip in " + scene)
        target = int.from_bytes(reference, "little")
        changed = [(int.from_bytes(glyphs(i,finished), "little") ^ target).bit_count() for i in range(a,b)]
        # A blinking Windows insertion caret covers about 30 to 60 pixels.
        cursor = 240 if stem in ("Prose-reading","Prose-passage") else 105 if stem.startswith("Prose-Windows") else 50
        tolerance = max(cursor, round(0.03*pixels))
        bad = sum(n > tolerance for n in changed)
        result[scene] = {"frames": len(changed), "changedFrames": bad,
                         "maxDifferentPixels": max(changed), "limit": tolerance, "inkPixels": pixels}
        print("Decoded word region", scene, result[scene], flush=True)
        if negative and bad < 3:
            raise ValueError("Missed the known overlapping preview in " + scene)
        if not negative and bad:
            raise ValueError("Visible text changed during review in " + scene)
    return result


if __name__ == "__main__":
    import sys
    inspect(Path(sys.argv[1]), "Prose-styles", negative=True)
    inspect(Path(sys.argv[1]), "Prose-Windows")
