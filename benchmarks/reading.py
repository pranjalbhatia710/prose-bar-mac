"""Pin a single CC BY 4.0 LibriSpeech reading for the audible UI recording.

LibriSpeech dev-clean 1272-135031-0018, Panayotov et al., OpenSLR 12.
https://www.openslr.org/12/ and https://creativecommons.org/licenses/by/4.0/
The Hugging Face subset is a convenient mirror. Decode losslessly to mono
signed 16-bit PCM. No narration, time compression or synthesized words.
"""
from hashlib import sha256
import io
import os
from pathlib import Path
import subprocess
from urllib.request import urlopen
import wave

import imageio_ffmpeg
import pyarrow as pa
import pyarrow.parquet as pq


CLIP = "1272-135031-0018"
REVISION = "5be91486e11a2d616f4ec5db8d3fd248585ac07a"
URL = ("https://huggingface.co/datasets/hf-internal-testing/librispeech_asr_dummy/resolve/"
       + REVISION + "/clean/validation-00000-of-00001.parquet")
EXPECTED = "4e69a06fa5edc90921e5e7e39a7084881f8b3ed9c805c574f4f39c6fde27c603"


def main():
    if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
        raise SystemExit("Prepare the reading on a disposable hosted machine.")
    dest = Path(os.environ["RUNNER_TEMP"])/("LibriSpeech-"+CLIP+".wav")
    with urlopen(URL,timeout=30) as response:
        data = response.read(9192060)
    if len(data) != 9192059 or sha256(data).hexdigest() != EXPECTED:
        raise ValueError("The fixture mirror changed")
    table = pq.read_table(pa.BufferReader(data), columns=["audio","text","id"])
    row, = (r for r in table.to_pylist() if r["id"] == CLIP)
    source = row["audio"]["bytes"]
    if (row["text"].strip() != "OH NO I'M QUITE SURE HE DIDN'T" or not source
            or not source.startswith((b"fLaC",b"RIFF"))):
        raise ValueError("Unexpected reference")
    raw = subprocess.run([imageio_ffmpeg.get_ffmpeg_exe(),"-nostdin","-v","error","-protocol_whitelist","pipe",
                          "-i","pipe:0","-map","0:a:0","-ac","1","-ar","16000","-t","7",
                          "-f","s16le","pipe:1"],input=source,check=True,capture_output=True,timeout=8).stdout
    if not 32000 <= len(raw) < 224000 or len(raw)%2:
        raise ValueError("Missing or overly long audio")
    out = io.BytesIO()
    with wave.open(out,"wb") as wav:
        wav.setparams((1,2,16000,0,"NONE","not compressed"))
        wav.writeframes(raw)
    payload = out.getvalue()
    with dest.open("xb") as handle:
        handle.write(payload)
    print("Reading",CLIP,len(raw)//2,"frames",sha256(payload).hexdigest(),len(payload),"bytes")


if __name__ == "__main__":
    main()
