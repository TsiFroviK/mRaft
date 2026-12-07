#!/usr/bin/env python3
"""Install the macOS audio plugins from the user's FMOD for Unity package."""

import argparse
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile


VERSION = 0x00020215
BUNDLES = ("fmodstudio.bundle", "resonanceaudio.bundle")
SDK = PurePosixPath("Assets/Plugins/FMOD")
MAC_LIB = SDK / "platforms/mac/lib"
WRAPPER = SDK / "src/fmod.cs"
DOWNLOAD = "https://www.fmod.com/download#unity"


def select(path):
    """Map only official runtime and version files into private staging."""
    if path == WRAPPER:
        return Path("fmod.cs")
    if MAC_LIB not in path.parents:
        return None
    names = path.relative_to(MAC_LIB).parts
    if names[0] in BUNDLES and not path.name.endswith(".meta"):
        return Path(*names)
    return None


def unpack(package, stage):
    # Unity maps GUIDs to project-relative paths; unpacking all platforms would waste disk.
    by_guid = {}
    with tarfile.open(package, "r|*") as archive:
        for item in archive:
            parts = PurePosixPath(item.name).parts
            if len(parts) != 2 or parts[1] != "pathname" or not item.isfile():
                continue
            if item.size > 32768:
                raise ValueError("Invalid Unity asset pathname.")
            path = PurePosixPath(archive.extractfile(item).read().decode("utf-8-sig").rstrip("\r\n\0"))
            if path.is_absolute() or ".." in path.parts:
                raise ValueError("Invalid Unity project path.")
            target = select(path)
            if target:
                by_guid[parts[0]] = target
    with tarfile.open(package, "r|*") as archive:
        for item in archive:
            parts = PurePosixPath(item.name).parts
            if len(parts) < 2 or parts[1] != "asset" or parts[0] not in by_guid:
                continue
            if ".." in parts or item.issym() or item.islnk():
                raise ValueError("Unexpected link or parent path in an FMOD plugin.")
            if not item.isfile() or item.name.endswith(".meta"):
                continue
            target = stage / by_guid[parts[0]]
            target = target.joinpath(*parts[2:])
            target.parent.mkdir(exist_ok=True, parents=True)
            with target.open("xb") as out:
                shutil.copyfileobj(archive.extractfile(item), out)


def from_project(project, stage):
    root = project if (project / "src/fmod.cs").is_file() else project / SDK
    shutil.copyfile(root / "src/fmod.cs", stage / "fmod.cs")
    for bundle in BUNDLES:
        shutil.copytree(root / "platforms/mac/lib" / bundle, stage / bundle,
                        ignore=shutil.ignore_patterns("*.meta"))


def validate(stage, arch):
    wrapper = stage / "fmod.cs"
    if not wrapper.is_file():
        raise ValueError("Missing Assets/Plugins/FMOD/src/fmod.cs. Select the full FMOD Unity package.")
    field = re.search(rb"\bconst\s+int\s+number\s*=\s*(0x[0-9a-fA-F]+)\s*;", wrapper.read_bytes())
    if not field or int(field.group(1), 16) != VERSION:
        raise ValueError("Raft requires the FMOD for Unity 2.02.15 packaged with its managed bindings.")
    for bundle in BUNDLES:
        contents = stage / bundle / "Contents"
        with (contents / "Info.plist").open("rb") as plist:
            name = plistlib.load(plist).get("CFBundleExecutable")
        if name != Path(bundle).stem:
            raise ValueError(f"Unexpected CFBundleExecutable inside {bundle}: {name!r}")
        binary = contents / "MacOS" / name
        slices = subprocess.check_output(["/usr/bin/lipo", "-archs", str(binary)], text=True).split()
        if arch not in slices:
            raise ValueError(f"{bundle} has {', '.join(slices)}; the build needs {arch}.")
        binary.chmod(0o755)
        print(f"{bundle}: {' '.join(slices)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--package", type=Path, default=os.environ.get("FMOD_UNITY_PACKAGE"),
                        help="FMOD for Unity 2.02.15 .unitypackage, imported project or Assets/Plugins/FMOD")
    parser.add_argument("--plugins", type=Path, required=True, help="PlugIns folder inside the staged app")
    parser.add_argument("--arch", choices=("arm64", "x86_64"), required=True)
    args = parser.parse_args()
    if not args.package:
        parser.exit(2, f"Supply FMOD for Unity 2.02.15 via --package or FMOD_UNITY_PACKAGE.\n{DOWNLOAD}\n")
    package = args.package.expanduser()
    args.plugins.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.plugins, prefix=".mraft-audio-") as work:
        stage = Path(work)
        if package.is_dir():
            from_project(package, stage)
        else:
            unpack(package, stage)
        validate(stage, args.arch)
        for name in BUNDLES:
            if os.path.lexists(args.plugins / name):
                raise ValueError(f"Expected clean staging; already present: {args.plugins / name}")
        for name in BUNDLES:
            (stage / name).rename(args.plugins / name)
        libraries = args.plugins.parent / "Libraries"
        libraries.mkdir(exist_ok=True)
        (libraries / "libfmodstudio.dylib").symlink_to(
            "../Plugins/fmodstudio.bundle/Contents/MacOS/fmodstudio")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, tarfile.TarError, subprocess.SubprocessError, plistlib.InvalidFileException) as exc:
        sys.exit(f"FMOD: {exc}")
