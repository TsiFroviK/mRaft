"""Keep Raft's post-exposure multiplier outside the float3 LUT upload."""

import re
import struct


def correct_uber_exposure(entries, form):
    if form["m_Name"] != "Hidden/Post FX/Uber Shader":
        return
    programs = set()
    parameters = set()
    for sub in form["m_SubShaders"]:
        for shader_pass in sub["m_Passes"]:
            fragment = shader_pass["progFragment"]
            for choices, indices in zip(fragment["m_PlayerSubPrograms"], fragment["m_ParameterBlobIndices"]):
                for choice, param in zip(choices, indices):
                    if b"_ExposureEV\0" in entries[param]:
                        parameters.add(param)
                        programs.add(choice["m_BlobIndex"])
    if not programs:
        raise ValueError("Missing exposure property in Raft's post-processing uber shader")
    for index in parameters:
        raw = bytearray(entries[index])
        # Compiled Unity 2021 parameter records use length-prefixed UTF-8 names
        # padded to four bytes. A reflected vector is six little-endian words.
        cb = raw.index(struct.pack("<I", 8) + b"$Globals") + 12
        name = b"_ExposureEV"
        pos = raw.index(struct.pack("<I", len(name)) + name) + 4 + ((len(name) + 3) & ~3)
        if struct.unpack_from("<I", raw, cb)[0] != 288 or struct.unpack_from("<I", raw, pos + 20)[0] != 204:
            raise ValueError("Unexpected Raft exposure offset or constant buffer size")
        struct.pack_into("<I", raw, cb, 304)
        struct.pack_into("<I", raw, pos + 20, 288)
        entries[index] = raw
    for index in programs:
        raw = entries[index]
        if struct.unpack_from("<II", raw) != (202012090, 24):
            raise ValueError("Expected Unity 2021 Metal fragment program")
        pos = 28
        for _ in range(struct.unpack_from("<I", raw, 24)[0]):
            pos = (pos + 4 + struct.unpack_from("<I", raw, pos)[0] + 3) & ~3
        length = struct.unpack_from("<I", raw, pos)[0]
        payload = raw[pos + 4:pos + 4 + length]
        header, msl = payload[:60], bytes(payload[60:]).decode()
        cbtype = re.search(r"\bconstant (\w+)& cb0_0 \[\[buffer\(0\)\]\]", msl)
        if not cbtype:
            raise ValueError("Missing Metal post-processing globals")
        declaration = rf"(struct {cbtype[1]}\s*\{{\s*float4 _m0\[)\d+(\];)"
        msl, defined = re.subn(declaration, r"\g<1>19\2", msl)
        msl, reads = re.subn(r"\bcb0_0\._m0\[12u\]\.(w+)\b",
                             lambda m: "cb0_0._m0[18u]." + "x" * len(m[1]), msl)
        if defined != 1 or reads != 1:
            raise ValueError("Unexpected Metal post-exposure read")
        target = header + msl.encode()
        tail = raw[(pos + 4 + length + 3) & ~3:]
        entries[index] = raw[:pos] + struct.pack("<I", len(target)) + target + bytes(-len(target) % 4) + tail
