#!/usr/bin/env python3
"""Install Microsoft's matching macOS Party Unity plug-in in a staging bundle."""

import argparse
import hashlib
from pathlib import Path
import shutil
import sys
import tarfile
import tempfile
import urllib.request


REVISION = "e4e4fbbccb0b68dced80a22fc49e9330d77ed471"
FILENAME = "playfab-party.1.10.5.0-main.0-3.18.2025.unitypackage"
URL = f"https://media.githubusercontent.com/media/PlayFab/PlayFabPartyUnity/{REVISION}/{FILENAME}"
PACKAGE_HASH = "bbe62f28ffcff8514367823094f81215d83fe2398ad6019d19a6136783ee2f77"
WINDOWS_HASH = "037cafb5b3682a4eab8d55a72ed79bbe8d2a73eac524ad65377217ac67b9f222"
PLUGIN = "PlayFabPartyMacOS.bundle"
EXECUTABLE = "Contents/MacOS/PlayFabPartyMacOS"
# Unity packages store asset paths separately from their GUID-named payloads.
ASSETS = {
    "3331c064984b44143b3c18ab69f35fd7/asset": EXECUTABLE,
    "7bf438411fadf4c2da6857dbe881b9a6/asset": "Contents/Info.plist",
}


def digest(path):
    with path.open("rb") as stream:
        sha = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            sha.update(chunk)
    return sha.hexdigest()


def prepare(source, app):
    windows = source / "Raft_Data/Plugins/x86_64/PartyWin32.dll"
    if digest(windows) != WINDOWS_HASH:
        raise ValueError("This PartyWin32.dll does not match the supported release 1.10.5")
    contents = app / "Contents"
    managed = contents / "Resources/Data/Managed"
    if not (managed / "Assembly-CSharp.dll").is_file() or managed.resolve() == (source / "Raft_Data/Managed").resolve():
        raise ValueError("Expected Assembly-CSharp.dll in a separate staged macOS app")
    libraries = contents / "Libraries"
    alias = libraries / "libPartyWin32.dylib"
    native = contents / "Plugins" / PLUGIN / EXECUTABLE
    if (alias.exists() or alias.is_symlink()) and alias.resolve() != native.resolve():
        raise ValueError(f"Conflicting staged library at {alias}")
    with tempfile.TemporaryDirectory(prefix="mraft-party-") as directory:
        work = Path(directory)
        package = work / FILENAME
        with urllib.request.urlopen(URL, timeout=90) as remote, package.open("wb") as saved:
            shutil.copyfileobj(remote, saved)
        if digest(package) != PACKAGE_HASH:
            raise ValueError("Party SDK archive failed SHA-256 verification")
        # Walk once in archive order. Skip the SDK's large debug symbols.
        with tarfile.open(package, "r|gz") as archive:
            for entry in archive:
                if entry.name in ASSETS and entry.isfile():
                    target = work / PLUGIN / ASSETS[entry.name]
                    target.parent.mkdir(parents=True, exist_ok=True)
                    with archive.extractfile(entry) as src, target.open("wb") as dst:
                        shutil.copyfileobj(src, dst)
        bundle = work / PLUGIN
        for name in ASSETS.values():
            if not (bundle / name).is_file():
                raise ValueError(f"Missing SDK asset: {name}")
        (bundle / EXECUTABLE).chmod(0o755)
        shutil.copytree(bundle, contents / "Plugins" / PLUGIN, dirs_exist_ok=True)
        # Unity's embedded Mono resolves the original PartyWin32 DllImport here.
        libraries.mkdir(exist_ok=True)
        if not alias.is_symlink():
            alias.symlink_to(f"../Plugins/{PLUGIN}/{EXECUTABLE}")
    print("Installed PlayFab Party Unity 1.10.5 for macOS.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--app", type=Path, required=True)
    args = parser.parse_args()
    try:
        prepare(args.source.resolve(), args.app.resolve())
    except (OSError, ValueError, tarfile.TarError) as error:
        sys.exit(f"PlayFab Party preparation failed: {error}")


if __name__ == "__main__":
    main()
