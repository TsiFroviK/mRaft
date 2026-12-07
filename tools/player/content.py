"""Stage the files of Steam build 22312909 in a newly created Mac player."""
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys

import UnityPy
from icon import extract

HERE = Path(__file__).parent
VERSION = b"2021.3.45f2\0"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def change_target(path):
    # SerializedFile v22 places the little-endian BuildTarget immediately
    # after the NUL-terminated engine version in its metadata stream.
    with path.open("r+b") as f:
        header = f.read(48)
        if (struct.unpack_from(">I", header, 8)[0] != 22 or header[16] != 0
                or f.read(len(VERSION)) != VERSION or f.read(4) != struct.pack("<i", 19)):
            raise ValueError(f"{path.name}: unexpected Windows serialized file header")
        f.seek(-4, os.SEEK_CUR)
        f.write(struct.pack("<i", 2))


def configure_build(data):
    path = data / "globalgamemanagers"
    env = UnityPy.load(str(path))
    settings = next(o for o in env.objects if o.type.name == "BuildSettings")
    obj = settings.read_typetree()
    if obj["m_GraphicsAPIs"] != [2] or len(obj["scenes"]) != 40:
        raise ValueError("Unexpected Raft build settings or scene count")
    obj["m_GraphicsAPIs"] = [16]
    settings.save_typetree(obj)
    path.write_bytes(env.file.save())
    for path in [path, data / "Resources/unity_builtin_extra", *data.glob("*.assets"), *data.glob("level*")]:
        if path.suffix == ".resS":
            continue
        change_target(path)


def stage(source, app, profile):
    contents = app / "Contents"
    data = contents / "Resources/Data"
    raw = source / "Raft_Data"
    data.mkdir(parents=True)
    # Clone on APFS where available; the entire directory is private staging.
    for line in (HERE / "windows-22312909.sha256").read_text().splitlines():
        _, rel = line.split("  ", 1)
        if not rel.startswith("Raft_Data/") or rel.startswith("Raft_Data/Plugins/"):
            continue
        name = Path(rel).relative_to("Raft_Data")
        if name.as_posix() == "Resources/unity default resources":
            continue
        target = data / name
        target.parent.mkdir(parents=True, exist_ok=True)
        if subprocess.run(["/bin/cp", "-cp", raw / name, target], stderr=subprocess.DEVNULL).returncode:
            shutil.copyfile(raw / name, target)
        target.chmod(target.stat().st_mode | 0o200)
    (data / "Resources/unity default resources").symlink_to("../../unity default resources")
    configure_build(data)
    for row in (HERE / "mono-profile.txt").read_text().splitlines():
        rel, win_hash, mac_hash = row.split()
        target = data / "Managed" / Path(rel).name
        if digest(target) != win_hash or digest(profile / rel) != mac_hash:
            raise ValueError(f"Wrong Unity Mono profile for {rel}")
        shutil.copyfile(profile / rel, target)

    extract(source / "Raft.exe", contents / "Resources/Raft.icns")
    (contents / "MacOS/UnityPlayer").rename(contents / "MacOS/Raft")
    info = dict(CFBundleExecutable="Raft", CFBundleIdentifier="local.mraft.player",
                CFBundleDisplayName="Raft", CFBundleName="Raft", CFBundlePackageType="APPL",
                CFBundleIconFile="Raft.icns", CFBundleShortVersionString="1.1.01",
                CFBundleVersion="22312909", CFBundleSupportedPlatforms=["MacOSX"],
                LSMinimumSystemVersion="11.0", NSMainNibFile="MainMenu",
                NSPrincipalClass="PlayerApplication", NSHighResolutionCapable=True,
                LSApplicationCategoryType="public.app-category.games",
                NSMicrophoneUsageDescription="Raft uses the microphone for in-game voice chat.")
    with (contents / "Info.plist").open("wb") as file:
        plistlib.dump(info, file)
    (contents / "Resources/steam_appid.txt").write_text("648800\n")
    (contents / "MacOS/steam_appid.txt").symlink_to("../Resources/steam_appid.txt")


if __name__ == "__main__":
    stage(*(Path(arg).resolve() for arg in sys.argv[1:]))
