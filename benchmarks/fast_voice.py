"""Generate one synthetic local test take on an isolated CPU runner.

The source sentence already appears in the public Prose Pad test. The
synthesizer and voice files never enter the applications or installers.
"""
import hashlib
import os
from pathlib import Path
import subprocess
import urllib.request
import wave

import imageio_ffmpeg
from piper_tts import PiperVoice, SynthesisConfig

PROMPT = "I just wanted to let you know that I will send the revised drawings by noon on Tuesday."
MODEL = "en_US-ljspeech-medium.onnx"
BASE = ("https://huggingface.co/rhasspy/piper-voices/resolve/"
        "787e2bde51f316fdd6727dbe37b765f37c766413/en/en_US/ljspeech/medium/")


def fetch(folder, name, sha):
    path = folder / name
    with urllib.request.urlopen(BASE + name, timeout=50) as response, path.open("xb") as output:
        digest = hashlib.sha256()
        while block := response.read(1_048_576):
            if output.tell() + len(block) > 80_000_000:
                raise RuntimeError("Unexpected model file size")
            output.write(block)
            digest.update(block)
    if digest.hexdigest() != sha:
        raise RuntimeError("Unexpected voice object " + name)
    return path


def main():
    if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
        raise RuntimeError("Hosted fixture only")
    folder = Path(os.environ["RUNNER_TEMP"])
    path = fetch(folder, MODEL, "6f52a751e2349abe7a76735eb09dc1875298c77ea2342ffd2fef79ff81b87f22")
    fetch(folder, MODEL + ".json", "141d612cc0a95ed7efc1ca936b845c2364967f2e9217c5dbfcf69fc4d6c65860")
    voice = PiperVoice.load(str(path))
    speech = folder / "example.wav"
    output = folder / "Prose-pace.wav"
    settings = SynthesisConfig(length_scale=0.88, noise_scale=0.32, noise_w_scale=0.2)
    with wave.open(str(speech), "wb") as stream:
        voice.synthesize_wav(PROMPT, stream, syn_config=settings)
    # Normalize the file format only. Keep all audio at its original pace.
    subprocess.run([imageio_ffmpeg.get_ffmpeg_exe(), "-v", "error", "-nostdin", "-i", str(speech),
                    "-ar", "16000", "-ac", "1", "-f", "s16le", str(folder/"speech.raw")], check=True)
    data = (folder / "speech.raw").read_bytes()
    if len(data) % 2 or not 32000*2 < len(data) < 32000*9:
        raise ValueError("Unexpected audio length")
    with wave.open(str(output),"wb") as stream:
        stream.setparams((1, 2, 16000, 0, 'NONE', 'not compressed'))
        stream.writeframes(data)
    print("Piper, en_US-ljspeech-medium. Synthetic fixture. Words", len(PROMPT.split()),
          "samples", len(data)//2, "words/min", round(len(PROMPT.split())*60*32000/len(data)),
          "SHA256", hashlib.sha256(output.read_bytes()).hexdigest())


if __name__ == "__main__":
    main()
