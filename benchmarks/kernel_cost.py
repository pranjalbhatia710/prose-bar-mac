"""Time the encoder alone, without audio or decoder output. Hosted experiment."""
from collections import Counter
import hashlib
import os
from statistics import median
import sys
import time


def run():
    import coremltools as ct
    import numpy as np
    from coremltools.proto.FeatureTypes_pb2 import ArrayFeatureType
    task = sys.argv[1]
    source = "Encoder.mlpackage"
    if task == "unpack":
        # This test changes the storage representation only. Never ship
        # expanded weights or publish any of the temporary model components.
        m = ct.models.MLModel(source, skip_model_load=True)
        decomp = ct.optimize.coreml.decompress_weights(m)
        decomp.save("Uncompressed.mlpackage")
        return
    if task == "expanded":
        source = "Uncompressed.mlpackage"
    start = time.perf_counter()
    placement = ct.ComputeUnit.CPU_AND_GPU if task in ("gpu","fastGPU") else ct.ComputeUnit.CPU_ONLY
    hints = ({"specializationStrategy": ct.SpecializationStrategy.FastPrediction}
             if task in ("prefer","fastGPU") else None)
    m = ct.models.MLModel(source, compute_units=placement,optimization_hints=hints)
    spec = m.get_spec()
    block = next(iter(spec.mlProgram.functions["main"].block_specializations.values()))
    print("KERNEL", task, "load", round(time.perf_counter()-start,2),
          dict(Counter(op.type for op in block.operations)), flush=True)
    arrays = {}
    for f in spec.description.input:
        attr = f.type.multiArrayType
        shape = tuple(attr.shape)
        dtype = {ArrayFeatureType.FLOAT16:np.float16, ArrayFeatureType.FLOAT32:np.float32,
                 ArrayFeatureType.INT32:np.int32}[attr.dataType]
        if f.name == "mel":
            # Simulate a front end with 245 real mel frames and silence
            # outside them. Use the same nonuniform input in each process.
            a = np.zeros(shape,dtype=dtype)
            a[..., :245] = np.random.default_rng(7491).standard_normal((1,128,245)).astype(dtype)
        else:
            assert dtype == np.int32 and shape == (1,), (f.name,dtype,shape)
            a = np.array([245],dtype=dtype)
        arrays[f.name] = a
    durations = []
    for i in range(6):
        now = time.perf_counter()
        outputs = m.predict(arrays)
        durations.append(round(1000*(time.perf_counter()-now),1))
        assert np.all(np.isfinite(outputs["encoder"]))
    active = int(outputs["encoder_length"].item())
    result = outputs["encoder"][...,:active]
    print("STORAGE",task,"timings",durations,"median",median(durations[1:]),"active",active,
          "hash",hashlib.sha256(result.tobytes()).hexdigest(),flush=True)
    if task == "packed":
        np.save("baseline.npy",result)
    else:
        baseline = np.load("baseline.npy",allow_pickle=False)
        print("DIFFERENCE",task,"max",float(np.max(np.abs(result-baseline))),
              "mean",float(np.mean(np.abs(result-baseline))),flush=True)


if __name__ == "__main__":
    if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
        sys.exit("Restricted to disposable builders")
    run()
