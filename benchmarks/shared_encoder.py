"""Experiment: keep the same weights outside a two-way ML Program branch.

Only the disposable runner builds this graph. Never substitute its output
for an app transcript without comparing real speech to the original model.
"""
from copy import deepcopy
from pathlib import Path
import os
import sys
import time

import coremltools as ct
from coremltools.converters.mil.mil import Builder as mb, types
from coremltools.proto import Model_pb2
import numpy as np
from short_encoder import GRAPH, get, specialize, shape, checked


def op_list(model):
    return next(iter(model.mlProgram.functions["main"].block_specializations.values()))


def template(n, m, fp16):
    dtype = types.fp16 if fp16 else types.fp32

    @mb.program(input_specs=[mb.TensorSpec((1,), dtype=types.int32),
                             mb.TensorSpec((1,1024,n), dtype=dtype),
                             mb.TensorSpec((1,1024,m), dtype=dtype)],
                opset_version=ct.target.iOS17)
    def net(switch_frames, small_value, large_value):
        pred = mb.squeeze(x=mb.less_equal(x=switch_frames,y=np.array([(n-2)*8],dtype=np.int32)),
                          axes=[0])
        return mb.cond(pred=pred,
                       _true_fn=lambda: mb.pad(x=small_value,pad=[0,m-n],mode="constant"),
                       _false_fn=lambda: mb.identity(x=large_value))

    return ct.convert(net,convert_to="mlprogram",minimum_deployment_target=ct.target.iOS17,
                      compute_precision=ct.precision.FLOAT32,skip_model_load=True).get_spec()


def rename(op, lookup):
    if "name" in op.attributes:
        names = op.attributes["name"].immediateValue.tensor.strings.values
        if names:
            names[0] = lookup.get(names[0],names[0])
    for arg in op.inputs.values():
        for item in arg.arguments:
            if item.name in lookup:
                item.name = lookup[item.name]
    for out in op.outputs:
        out.name = lookup.get(out.name,out.name)


def build(n=64,m=112):
    raw = get("Data/com.apple.CoreML/model.mlmodel",GRAPH)
    small, big = (Model_pb2.Model.FromString(specialize(raw,k)) for k in (n,m))
    a, b = op_list(small), op_list(big)
    boundary = {i.name for i in big.mlProgram.functions["main"].inputs}
    length, = boundary - {"mel"}
    outputs = {v.name:v for op in b.operations for v in op.outputs if v.name in b.outputs}
    print("Contract",length,list(b.outputs),shape(outputs["encoder"]),big.specificationVersion,flush=True)
    spec = template(n,m,outputs["encoder"].type.tensorType.dataType == ct.proto.MIL_pb2.FLOAT16)
    top = op_list(spec)
    cond, = (deepcopy(op) for op in top.operations if op.type == "cond")
    shared = []
    byname = {o.outputs[0].name:o for o in a.operations}
    hoisted = set()
    for op in b.operations:
        out = op.outputs[0].name
        if (op.type.startswith("const") and byname.get(out) == op
                and all(not item.name or item.name in hoisted
                        for arg in op.inputs.values() for item in arg.arguments)):
            shared.append(deepcopy(op))
            hoisted.add(out)
    checked(sum(s.type=="constexpr_lut_to_dense" for s in shared)>200,"Unshared weights")
    print("Hoisted",len(shared),"of",len(b.operations),flush=True)
    for original in top.operations:
        if original.type == "cond":
            break
        op = deepcopy(original)
        rename(op,{"switch_frames":length})
        shared.append(op)
    for idx,(src,block) in enumerate(zip((a,b),cond.blocks)):
        # Keep the constant pad and the pad operation from the compiler's
        # template. The true branch uses this padding after the short graph.
        extra = list(deepcopy(block).operations)
        del block.operations[:]
        key = "prose_short_" if idx == 0 else "prose_mid_"
        lookup = {v.name:key+v.name for op in src.operations for v in op.outputs if v.name not in hoisted}
        body = []
        for original in src.operations:
            if original.outputs[0].name in hoisted:
                continue
            op = deepcopy(original)
            checked(not op.blocks,"Unexpected nested operation")
            rename(op,lookup)
            body.append(op)
        value = lookup["encoder"]
        if idx == 0:
            for op in extra:
                rename(op,{"small_value":value})
                body.append(op)
                if op.type == "pad":
                    value = op.outputs[0].name
            checked(value != lookup["encoder"],"Missing output padding")
        block.operations.extend(body)
        block.outputs[:] = [value,lookup["encoder_length"]]
    del cond.outputs[:]
    cond.outputs.extend([deepcopy(outputs[k]) for k in ("encoder","encoder_length")])
    del b.operations[:]
    b.operations.extend(shared+[cond])
    return big.SerializeToString(deterministic=True)


def timing(src):
    start = time.perf_counter()
    model = ct.models.MLModel(str(src),compute_units=ct.ComputeUnit.CPU_ONLY)
    spec = model.get_spec()
    dtype = {65552:np.float16,65568:np.float32}
    x = next(f for f in spec.description.input if f.name=="mel")
    array_type = dtype[x.type.multiArrayType.dataType]
    length, = (f.name for f in spec.description.input if f.name!="mel")
    print("SHARED load",round(time.perf_counter()-start,2),flush=True)
    for t in [245,725,245,725,492,500,800,770,450,248,840,734,244]:
        value = np.zeros((1,128,1501),dtype=array_type)
        value[...,:t] = np.random.default_rng(7491).standard_normal((1,128,t)).astype(array_type)
        inputs = {"mel":value,length:np.array([t],dtype=np.int32)}
        start = time.perf_counter()
        out = model.predict(inputs)
        dt = time.perf_counter()-start
        n = int(out["encoder_length"].item())
        y = out["encoder"]
        checked(n == (t+7)//8 and np.all(np.isfinite(y)),"Bad output")
        path = Path(f"probe-{t}.npy")
        if not path.exists():
            np.save(path,y[...,:n])
            print("CONTROL",t,int(1000*dt),flush=True)
        else:
            base = np.load(path,allow_pickle=False)
            print("SHARED",t,int(1000*dt),"difference",float(np.abs(y[...,:n]-base).max()),flush=True)


if __name__ == "__main__":
    checked(os.environ.get("RUNNER_ENVIRONMENT")=="github-hosted","Hosted only")
    if sys.argv[1] == "build":
        Path("Shared.mlmodel").write_bytes(build())
    else:
        timing(Path("Encoder.mlpackage"))
