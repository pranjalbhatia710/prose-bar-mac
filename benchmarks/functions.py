"""Try a single compiled asset containing all three fixed frame counts.

This is a runner-only measurement. Use one exact original weight blob and
pin every structure derived from it. Predict with the same three lengths
in separate and combined processes and compare their active frames.
"""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import time

import coremltools as ct
from coremltools.proto import Model_pb2
import numpy as np
from short_encoder import checked, GRAPH, get, specialize, WEIGHTS

counts = [64,112,188]
root = Path("Encoder.mlpackage")
core = root/"Data/com.apple.CoreML"


def compile_asset(name,data):
    folder = Path(str(name))
    folder.mkdir()
    (core/"model.mlmodel").write_bytes(data)
    subprocess.run(["xcrun","coremlcompiler","compile",str(root),str(folder)],timeout=60,check=True)
    weights = folder/"Encoder.mlmodelc/weights/weight.bin"
    with weights.open("rb") as f:
        digest = hashlib.sha256()
        for piece in iter(lambda:f.read(1<<20),b""):
            digest.update(piece)
    checked(digest.hexdigest()==WEIGHTS,"Rewritten weights")
    weights.unlink()
    os.link(core/"weights/weight.bin",weights)


def assemble(export=None):
    raw = get("Data/com.apple.CoreML/model.mlmodel",GRAPH)
    models = {n:Model_pb2.Model.FromString(raw if n==188 else specialize(raw,n)) for n in counts}
    group = Model_pb2.Model.FromString(raw)
    group.specificationVersion = 9
    program = group.mlProgram
    del program.functions["main"]
    meta = group.description
    del meta.input[:]
    del meta.output[:]
    for n,model in models.items():
        name = "enc_"+str(n)
        func = meta.functions.add()
        func.name = name
        func.input.extend(model.description.input)
        func.output.extend(model.description.output)
        program.functions[name].CopyFrom(model.mlProgram.functions["main"])
    meta.defaultFunctionName = "enc_188"
    if export:
        export.write_bytes(group.SerializeToString(deterministic=True))
        print("Combined graph",hashlib.sha256(export.read_bytes()).hexdigest())
        return
    compile_asset("all",group.SerializeToString(deterministic=True))
    for n,model in models.items():
        compile_asset(n,model.SerializeToString(deterministic=True))


def measure(group):
    raw = Model_pb2.Model.FromString((core/"model.mlmodel").read_bytes())
    attr = next(f for f in raw.description.input if f.name=="mel").type.multiArrayType
    dtype = {65552:np.float16,65568:np.float32}[attr.dataType]
    start = time.perf_counter()
    engines = {}
    for n in counts:
        folder = Path("all" if group else str(n))/"Encoder.mlmodelc"
        engines[n] = ct.models.CompiledMLModel(str(folder.absolute()),compute_units=ct.ComputeUnit.CPU_ONLY,
                                                function_name="enc_"+str(n) if group else None)
    print("FUNCTION",group,"load",round(time.perf_counter()-start,3),flush=True)
    sequence = [188,112,64,64,112,112,64,188,188,112,64,112,64,188,64,112]
    for i,n in enumerate(sequence):
        t = {64:245,112:725,188:1430}[n]
        pcm = np.zeros(tuple(attr.shape),dtype=dtype)
        pcm[...,:t] = np.random.default_rng(i+19).standard_normal((1,128,t)).astype(dtype)
        features = {"mel":pcm,"mel_length":np.array([t],dtype=np.int32)}
        start = time.perf_counter()
        output = engines[n].predict(features)
        dt = round(1000*(time.perf_counter()-start))
        active = int(output["encoder_length"].item())
        value = output["encoder"]
        checked(active==(t+7)//8 and value.shape==(1,1024,n) and np.all(np.isfinite(value)),"Invalid output")
        path = Path("original-"+str(i)+".npy")
        if not path.exists():
            np.save(path,value)
        ref = np.load(path,allow_pickle=False)
        print("FUNCTION",group,i,n,"ms",dt,"equal",np.array_equal(value,ref),flush=True)
        checked(np.array_equal(value,ref),"Different encoder features")


if __name__ == "__main__":
    checked(os.environ.get("RUNNER_ENVIRONMENT")=="github-hosted","Hosted runs only")
    if sys.argv[1]=="build":
        assemble()
    elif sys.argv[1]=="graph":
        assemble(Path(sys.argv[2])/"EncoderShared1.mlmodel")
    else:
        measure(sys.argv[1]=="multi")
