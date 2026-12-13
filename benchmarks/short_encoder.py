"""Build fixed-length graphs for the existing Parakeet TDT v3 weights.

The published encoder takes 1501 mel frames even for a two-second reply.
Keep the input contract, crop only *padded* mel columns, and centre the
relative position table at the same zero offset. No weight is re-quantized.
See mac/ShortEncoder.swift for the audio length guard.
"""
import copy
import hashlib
import os
from pathlib import Path
import sys
import urllib.request

REV = "7dd20fe6b1797d35f5e3307e8b1732d9a178edfe"
URL = "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml/resolve/" + REV
GRAPH = "cfec08b0fb04d25f7f61203e02571091e53d22fc85c47c5cc9699019d2ab0d2a"
MANIFEST = "ec703dd35ef85ec43965835943b1ea621fd3005257e2c74efee405eceaba8f1e"
WEIGHTS = "e2020f323703477a5b21d7c2d282c403e371afb5962e79877e3033e73ba6f421"


def checked(ok, detail):
    if not ok:
        raise ValueError(detail)


def get(name, digest):
    with urllib.request.urlopen(URL + "/mlpackages/Encoder.mlpackage/" + name, timeout=45) as r:
        data = r.read(1_000_000)
    checked(hashlib.sha256(data).hexdigest() == digest, "Unrecognized model file " + name)
    return data


def shape(value):
    return [d.constant.size for d in value.type.tensorType.dimensions]


def resize(value, dims):
    sizes = value.type.tensorType.dimensions
    checked(len(sizes) == len(dims), "Rank change")
    for dim, size in zip(sizes, dims):
        dim.constant.size = size


def replace_dims(dims, sizes):
    return [sizes.get(x, x) for x in dims]


def specialize(raw, n):
    from coremltools.proto import Model_pb2
    checked(32 <= n <= 128, "Invalid window")
    model = Model_pb2.Model()
    model.ParseFromString(raw)
    function = model.mlProgram.functions["main"]
    checked(len(function.block_specializations) == 1, "Expected a single specialization")
    block = next(iter(function.block_specializations.values()))
    ops = list(block.operations)
    names = {v.name: op for op in ops for v in op.outputs}
    print("Graph", model.specificationVersion, len(ops), list(names)[:7], list(block.outputs), flush=True)
    checked(shape(function.inputs[0]) == [1, 128, 1501], "Source input contract")
    checked(list(model.description.output[0].type.multiArrayType.shape) == [1,1024,188], "Encoder shape")
    checked(sum(o.type == "constexpr_lut_to_dense" for o in ops) > 200, "Missing trained layers")
    sizes = {1501: 8*n-3, 751: 4*n-1, 376: 2*n, 375: 2*n-1, 188: n, 196: n+8}
    number = 0
    # Use a copy of a typed MIL slice from this very graph. Both axes and
    # endpoint vectors are explicit. Avoid editing any packed weight offsets.
    example = next(o for o in ops if o.type == "slice_by_index" and len(shape(o.outputs[0])) == 4)
    proto = names[example.inputs["begin"].arguments[0].name]

    def constant(name, values):
        op = copy.deepcopy(proto)
        op.outputs[0].name = name
        op.attributes["name"].immediateValue.tensor.strings.values[0] = name
        value = op.attributes["val"]
        value.immediateValue.tensor.ints.values[:] = values
        resize(value, [len(values)])
        resize(op.outputs[0], [len(values)])
        return op

    def cropped(op, start, length):
        out = op.outputs[0]
        orig = out.name
        dims = shape(out)
        checked(start+length <= dims[-1], "Crop outside source")
        out.name = orig + "_full"
        cut = copy.deepcopy(example)
        cut.outputs[0].CopyFrom(out)
        cut.outputs[0].name = orig
        cut.attributes["name"].immediateValue.tensor.strings.values[0] = orig + "_crop"
        for k in list(cut.inputs):
            if k not in ("x", "begin", "end"):
                del cut.inputs[k]
        cut.inputs["x"].arguments[0].name = out.name
        for k in ("begin", "end"):
            cut.inputs[k].arguments[0].name = orig + "_" + k
        resize(cut.outputs[0], dims[:-1] + [length])
        return [op, constant(orig+"_begin", [0]*(len(dims)-1)+[start]),
                constant(orig+"_end", dims[:-1]+[start+length]), cut]

    result = []
    mel = positions = masks = indices = 0
    for op in ops:
        output = op.outputs[0]
        dims = shape(output)
        # The blank-recovery routine can deliberately declare all padded
        # frames valid. Never tell the decoder a position exists beyond the
        # returned tensor, even for that special case.
        if output.name == "encoder_length":
            checked(op.type == "cast" and dims == [1], "Length output changed")
            bound = constant("window_capacity",[n])
            limit = copy.deepcopy(next(item for item in ops if item.type == "add"))
            limit.type = "minimum"
            limit.attributes["name"].immediateValue.tensor.strings.values[0] = "window_length"
            limit.outputs[0].CopyFrom(output)
            output.name = "frames_before_limit"
            limit.inputs["x"].arguments[0].name = output.name
            limit.inputs["y"].arguments[0].name = "window_capacity"
            result.extend([op, bound, limit])
            continue
        if op.type == "cast" and dims == [1,128,1501]:
            result.extend(cropped(op, 0, sizes[1501]))
            mel += 1
            continue
        if op.type == "constexpr_lut_to_dense" and dims == [1,8,128,375]:
            result.extend(cropped(op, 188-n, 2*n-1))
            positions += 1
            continue
        if op.type == "const":
            value = op.attributes["val"]
            tensor = value.immediateValue.tensor
            if dims == [1,188]:
                checked(list(tensor.ints.values) == list(range(188)), "Unknown time vector")
                del tensor.ints.values[n:]
                indices += 1
            elif dims == [1,188,188]:
                checked(len(tensor.bools.values) == 188**2 and all(tensor.bools.values), "Attention mask changed")
                del tensor.bools.values[n*n:]
                masks += 1
            elif tensor.ints.values:
                tensor.ints.values[:] = replace_dims(tensor.ints.values, sizes)
            elif any(k in sizes for k in dims):
                raise ValueError("Unexpected learned dimension " + output.name + " " + str(dims))
            if any(k in sizes for k in dims):
                resize(value, replace_dims(dims,sizes))
        for out in op.outputs:
            dims = shape(out)
            if any(k in sizes for k in dims):
                resize(out, replace_dims(dims, sizes))
                number += 1
        result.append(op)
    print("Window",n,"columns",sizes[1501],"crops",mel,positions,"masks",masks,indices,"tensors",number)
    checked((mel,positions,masks,indices) == (1,24,1,1), "Unexpected encoder layout")
    del block.operations[:]
    block.operations.extend(result)
    model.description.output[0].type.multiArrayType.shape[-1] = n
    model.description.metadata.shortDescription = f"Prose {n} frames, same Parakeet TDT v3 weights"
    return model.SerializeToString(deterministic=True)


def generate(directory, windows):
    directory.mkdir(parents=True, exist_ok=True)
    (directory/"Manifest.json").write_bytes(get("Manifest.json", MANIFEST))
    raw = get("Data/com.apple.CoreML/model.mlmodel", GRAPH)
    for n in windows:
        data = specialize(raw, n)
        (directory/f"Encoder{n}.mlmodel").write_bytes(data)
        print("Short graph", n, len(data), hashlib.sha256(data).hexdigest(), flush=True)


if __name__ == "__main__":
    checked(os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted", "Builder only")
    generate(Path(sys.argv[1]), [int(x) for x in sys.argv[2:]])
