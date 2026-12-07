"""Rebuild Raft's macOS icon from the group icon inside the user's Raft.exe."""
from io import BytesIO
from pathlib import Path
import struct
import sys

import pefile
from PIL import Image


def extract(exe, output):
    with pefile.PE(str(exe)) as pe:
        resources = {group.id: group.directory.entries for group in pe.DIRECTORY_ENTRY_RESOURCE.entries}

        def payload(entry):
            desc = entry.directory.entries[0].data.struct
            return pe.get_data(desc.OffsetToData, desc.Size)

        icons = {entry.id: payload(entry) for entry in resources[3]}
        group = payload(resources[14][0])
        count = struct.unpack_from("<H", group, 4)[0]
        entries = bytearray(group[:6])
        images = bytearray()
        for i in range(count):
            pos = 6 + 14 * i
            ident = struct.unpack_from("<H", group, pos + 12)[0]
            entries.extend(group[pos:pos + 12])
            entries.extend(struct.pack("<I", 6 + count * 16 + len(images)))
            images.extend(icons[ident])
    with Image.open(BytesIO(entries + images)) as icon:
        icon.load()
        icon.convert("RGBA").save(output, format="ICNS")


if __name__ == "__main__":
    extract(Path(sys.argv[1]), Path(sys.argv[2]))
