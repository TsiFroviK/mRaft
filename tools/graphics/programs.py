"""Repackage Raft's Unity 2021 D3D11 programs and preserve Unity's resource ABI."""

import re
import struct
from collections import defaultdict

from lz4.block import compress, decompress
from exposure import correct_uber_exposure

STAGE = {15: 23, 16: 23, 17: 24, 18: 24}
METAL_HEADER = struct.pack("<12I", 0xF00DCAFE, 48, 5, 60, 0, 0, 0, 0, 0, 5, 0xFFFFFFFF, 0)
ARGUMENT = re.compile(r"\b(cb\d+_0|[stu]\d+) \[\[(buffer|sampler|texture)\((\d+)\)\]\]")


def dxbc_signature(dx, chunk):
    count = struct.unpack_from("<I", dx, 28)[0]
    for offset in struct.unpack_from(f"<{count}I", dx, 32):
        if dx[offset:offset + 4] != chunk:
            continue
        start = offset + 8
        rows = struct.unpack_from("<I", dx, start)[0]
        result = {}
        for i in range(rows):
            name, number, system, _, register, _ = struct.unpack_from("<6I", dx, start + 8 + i * 24)
            end = dx.index(0, start + name)
            semantic = dx[start + name:end].decode().upper()
            if not system:
                result[register] = semantic, number
        return result
    raise ValueError(f"DXBC signature {chunk!r} missing")


def channels(msl, dx):
    inputs = dxbc_signature(dx, b"ISGN")
    standard = {"POSITION": 0, "NORMAL": 1, "TANGENT": 2, "COLOR": 3,
                "BLENDWEIGHT": 12, "BLENDWEIGHTS": 12, "BLENDINDICES": 13}
    pairs = []
    for reg, attr in re.findall(r"\bv(\d+)\s*\[\[attribute\((\d+)\)\]\]", msl):
        name, index = inputs[int(reg)]
        if name == "TEXCOORD" and index < 8:
            chan = 4 + index
        elif index == 0 and name in standard:
            chan = standard[name]
        else:
            raise ValueError(f"unsupported Unity mesh channel {name}{index}")
        pairs.append((chan, 13 + int(attr)))
    pairs.sort(key=lambda pair: pair[1])
    mask = sum(1 << chan for chan in {p[0] for p in pairs})
    return struct.pack("<II", mask, len(pairs)) + b"".join(struct.pack("<II", *p) for p in pairs)


def buffer_reads(msl):
    # Unity binds StructuredBuffer as MTLBuffer. vkd3d expresses a DXBC SRV
    # DWORD load as a SPIR-V texel buffer read. Keep the DWORD index unchanged.
    pattern = r"texture_buffer<uint> (t\d+) \[\[texture\((\d+)\)\]\]"
    names = re.findall(pattern, msl)
    if not names:
        return msl
    msl = re.sub(pattern, r"const device uint* \1 [[buffer(\2)]]", msl)
    for name, _ in names:
        msl = msl.replace(name + ".read(", "mraft_read(" + name + ", ")
        if re.search(rf"\b{name}\s*\.", msl):
            raise ValueError(f"unsupported structured buffer operation on {name}")
    helper = "\ninline uint4 mraft_read(const device uint* data, uint i) { return uint4(data[i], 0u, 0u, 1u); }\n"
    return msl.replace("using namespace metal;", "using namespace metal;" + helper, 1)


def set_bindings(msl, expected):
    seen = set()

    def replace(match):
        name, kind, _ = match.groups()
        if name not in expected or expected[name][0] != kind:
            raise ValueError(f"unmatched Metal resource {name} ({kind})")
        binding = expected[name]
        if binding in seen:
            raise ValueError(f"overlapping Metal {binding} binding")
        seen.add(binding)
        return f"{name} [[{kind}({binding[1]})]]"

    return ARGUMENT.sub(replace, msl)


def gfx_buffer(register):
    # The current game uses CB0..10. Buffer SRVs use t0 and t1. Unity 2021
    # reserves high vertex buffer indices for mesh streams.
    if register not in (0, 1):
        raise ValueError(f"unexpected graphics buffer t{register}")
    return 11 + register


def inline_samplers(msl, states):
    declarations = []
    for register, state in sorted(states.items()):
        # Unity's serialized sampler state packs filter and U/V/W address modes.
        # Raft uses 0x54 (point, clamp on each axis) and 0x55 (bilinear, clamp).
        filters = {0x54: "nearest", 0x55: "linear"}
        if state not in filters:
            raise ValueError(f"unrecognized Unity inline sampler state {state:#x}")
        name = f"s{register}"
        msl, used = re.subn(rf", sampler {name} \[\[sampler\({register}\)\]\]", "", msl)
        if used > 1:
            raise ValueError(f"ambiguous Metal sampler argument {name}")
        if used:
            declarations.append(f"constexpr sampler {name}(coord::normalized, address::clamp_to_edge, "
                                f"filter::{filters[state]}, mip_filter::nearest);")
    if declarations:
        msl = msl.replace("using namespace metal;", "using namespace metal;\n" + "\n".join(declarations), 1)
    return msl


def graphic_program(raw, translate, sampler_states):
    version, kind = struct.unpack_from("<II", raw)
    if version != 202012090 or kind not in STAGE:
        raise ValueError("unexpected Unity GPU program format")
    pos = 28
    for _ in range(struct.unpack_from("<I", raw, 24)[0]):
        pos = (pos + 4 + struct.unpack_from("<I", raw, pos)[0] + 3) & ~3
    length = struct.unpack_from("<I", raw, pos)[0]
    original = raw[pos + 4:pos + 4 + length]
    start = original.index(b"DXBC", 0, 256)
    size = struct.unpack_from("<I", original, start + 24)[0]
    dx = original[start:start + size]
    if len(dx) != size:
        raise ValueError("truncated DXBC")
    stage = STAGE[kind]
    msl = buffer_reads(translate(dx, False))
    expected = {}
    for match in ARGUMENT.finditer(msl):
        name, argkind, _ = match.groups()
        register = int(re.search(r"\d+", name).group())
        slot = gfx_buffer(register) if name.startswith("t") and argkind == "buffer" else register
        expected[name] = (argkind, slot)
    msl = set_bindings(msl, expected)
    msl = inline_samplers(msl, sampler_states)
    signature = dxbc_signature(dx, b"OSGN" if stage == 23 else b"ISGN")

    def varying(match):
        reg = int(match[1])
        if reg not in signature:
            return match.group()
        name, idx = signature[reg]
        return f"user(mraft_{name.lower()}{idx})"

    msl = re.sub(r"user\(locn(\d+)\)", varying, msl)
    msl, changed = re.subn(r"\bmain0\b", "xlatMtlMain", msl)
    if not changed:
        raise ValueError("missing translated entry point")
    payload = METAL_HEADER + b"xlatMtlMain\0" + msl.encode()
    trailing = raw[(pos + 4 + length + 3) & ~3:]
    if stage == 23:
        trailing = channels(msl, dx)
    header = bytearray(raw[:pos])
    struct.pack_into("<I", header, 4, stage)
    return header + struct.pack("<I", len(payload)) + payload + bytes(-len(payload) % 4) + trailing


def shader_parameters(raw):
    data = bytearray(raw)
    samplers = {}
    pos = 0

    def word():
        nonlocal pos
        value = struct.unpack_from("<I", data, pos)[0]
        pos += 4
        return value

    def skip_name():
        nonlocal pos
        n = word()
        pos += (n + 3) & ~3

    def fields():
        nonlocal pos
        for _ in range(word()):
            skip_name()
            pos += 24

    if word() != 202012090:
        raise ValueError("unknown shader parameter table")
    for _ in range(word()):
        skip_name()
        word()
        fields()
        for _ in range(word()):
            skip_name()
            pos += 12
            fields()
    for _ in range(word()):
        skip_name()
        kind = word()
        if kind == 2:
            slot = struct.unpack_from("<I", data, pos)[0]
            struct.pack_into("<I", data, pos, gfx_buffer(slot))
        elif kind == 4:
            slot, state = struct.unpack_from("<II", data, pos)
            samplers[slot] = state
        widths = {0: 3, 1: 2, 2: 2, 4: 2}
        pos += 4 * widths[kind]
    if pos != len(data):
        raise ValueError("inconsistent serialized GPU bindings")
    return data, samplers


def convert_shader(tree, translate):
    if 14 in tree["platforms"]:
        return False
    if tree["platforms"] != [4]:
        raise ValueError(f"unexpected graphics platforms {tree['platforms']}")
    blob = bytes(tree["compressedBlob"])
    segs = [decompress(blob[o:o + n], uncompressed_size=z)
            for o, n, z in zip(tree["offsets"][0], tree["compressedLengths"][0], tree["decompressedLengths"][0])]
    count = struct.unpack_from("<I", segs[0])[0]
    entries = []
    for i in range(count):
        off, size, seg = struct.unpack_from("<III", segs[0], 4 + 12 * i)
        if off + size > len(segs[seg]):
            raise ValueError("truncated shader segment")
        entries.append(segs[seg][off:off + size])
    programs = {}
    parameters = {}
    form = tree["m_ParsedForm"]
    if form["m_Name"] == "Hidden/VR/BlitFromTex2DToTexArraySlice":
        # The Windows fallback uses a geometry shader. The first subshader
        # writes SV_RenderTargetArrayIndex directly in its vertex program.
        original = form["m_SubShaders"]
        supported = [sub for sub in original if not any(
            any(ps["progGeometry"]["m_PlayerSubPrograms"]) for ps in sub["m_Passes"])]
        if len(original) != 2 or len(supported) != 1:
            raise ValueError("unexpected Unity VR array-blit subshaders")
        form["m_SubShaders"] = supported
    for sub in form["m_SubShaders"]:
        for ps in sub["m_Passes"]:
            if any(ps["progGeometry"]["m_PlayerSubPrograms"]):
                raise ValueError(f"Metal geometry stage needs adaptation in {form['m_Name']}")
            ps["m_Platforms"] = [14 if p == 4 else p for p in ps["m_Platforms"]]
            for stage in ("Vertex", "Fragment", "Hull", "Domain", "RayTracing"):
                prog = ps["prog" + stage]
                common = {s["bindPoint"]: s["sampler"] for s in prog["m_CommonParameters"]["m_Samplers"]}
                for buf in prog["m_CommonParameters"]["m_BufferParams"]:
                    buf["m_Index"] = gfx_buffer(buf["m_Index"])
                for group, params in zip(prog["m_PlayerSubPrograms"], prog["m_ParameterBlobIndices"]):
                    if len(group) != len(params):
                        raise ValueError("mismatched program and parameter counts")
                    for choice, param in zip(group, params):
                        index = choice["m_BlobIndex"]
                        if param not in parameters:
                            entries[param], parameters[param] = shader_parameters(entries[param])
                        states = common | parameters[param]
                        if index not in programs:
                            entries[index] = graphic_program(entries[index], translate, states)
                            programs[index] = states
                        elif programs[index] != states:
                            raise ValueError("one GPU program uses incompatible inline sampler layouts")
                        choice["m_GpuProgramType"] = STAGE[choice["m_GpuProgramType"]]
    correct_uber_exposure(entries, form)
    result = bytearray(4 + 12 * count)
    struct.pack_into("<I", result, 0, count)
    for idx, raw in enumerate(entries):
        struct.pack_into("<III", result, 4 + 12 * idx, len(result), len(raw), 0)
        result.extend(raw)
    packed = compress(result, store_size=False)
    tree.update(platforms=[14], offsets=[[0]], compressedLengths=[[len(packed)]],
                decompressedLengths=[[len(result)]], compressedBlob=packed,
                stageCounts=[min(2, tree["stageCounts"][0])])
    return True


def convert_compute(tree, translate):
    if any(v["targetRenderer"] == 16 for v in tree["variants"]):
        return False
    source, = (v for v in tree["variants"] if v["targetRenderer"] == 2)
    for kernel in source["kernels"]:
        for _, variant in kernel["variantMap"]:
            dx = bytes(variant["code"])
            if dx[:4] != b"DXBC":
                raise ValueError("missing compute bytecode")
            msl = buffer_reads(translate(dx, True))
            counts = defaultdict(int)
            expected = {}
            for field, prefix in (("outBuffers", "u"), ("cbs", "cb"), ("inBuffers", "t"), ("textures", "t")):
                for resource in variant[field]:
                    kind = "buffer" if resource["texDimension"] == -1 else "texture"
                    reg = resource["bindPoint"]
                    name = f"cb{reg}_0" if prefix == "cb" else f"{prefix}{reg}"
                    slot = counts[kind]
                    counts[kind] += 1
                    expected[name] = kind, slot
                    resource["bindPoint"] = slot
                    sampler = resource["samplerBindPoint"]
                    if sampler >= 0:
                        expected[f"s{sampler}"] = "sampler", sampler
            if variant["builtinSamplers"]:
                raise ValueError("unhandled static sampler")
            msl = set_bindings(msl, expected)
            if "kernel void computeMain(" not in msl:
                raise ValueError("missing Metal compute entry point")
            header = struct.pack("<III4H", 0xDEADCAFE, 1, 20, *variant["threadGroupSize"], 1)
            variant["code"] = header + msl.encode() + b"\0"
    source["targetRenderer"] = 16
    tree["variants"] = [source]
    return True
