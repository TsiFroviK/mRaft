"""Rebuild Raft's macOS save path constructors from the original managed DLL."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "steam"))
from prepare import compiler, download, verify


def patch(source, app):
    managed = source / "Raft_Data/Managed"
    original = managed / "Assembly-CSharp.dll"
    dest = app / "Contents/Resources/Data/Managed/Assembly-CSharp.dll"
    if original.resolve() == dest.resolve() or not dest.is_file():
        raise ValueError("Expected a separate staged macOS app")
    verify(original, "0a6f0527856a9ce538d8d4217358b467c58fdcfad95e0ebebf9588c48f24f72e")
    verify(dest, "0a6f0527856a9ce538d8d4217358b467c58fdcfad95e0ebebf9588c48f24f72e")
    with tempfile.TemporaryDirectory(dir=dest.parent, prefix=".mraft-paths-") as directory:
        work = Path(directory)
        cmd = compiler(None, work)
        pkg = work / "cecil.nupkg"
        download("https://api.nuget.org/v3-flatcontainer/mono.cecil/0.11.6/mono.cecil.0.11.6.nupkg",
                 pkg, "d2a23832aaa948ba9a01acc42b5726e34c5f995958f1b30d45c0e7c70b3a72d5")
        with zipfile.ZipFile(pkg) as archive:
            (work / "Mono.Cecil.dll").write_bytes(archive.read("lib/netstandard2.0/Mono.Cecil.dll"))
        refs = ["mscorlib", "System", "System.Core", "netstandard"]
        exe = work / "SavePaths.exe"
        subprocess.run(cmd + ["-nologo", "-noconfig", "-nostdlib+", "-target:exe", "-out:" + str(exe),
                              "-r:" + str(work / "Mono.Cecil.dll"),
                              *["-r:" + str(managed / (name + ".dll")) for name in refs],
                              str(HERE / "SavePaths.cs")], check=True)
        if Path(cmd[0]).stem == "dotnet":
            runtime = {"runtimeOptions": {"tfm": "net8.0", "rollForward": "LatestMajor",
                                           "framework": {"name": "Microsoft.NETCore.App", "version": "8.0.0"}}}
            (work / "SavePaths.runtimeconfig.json").write_text(json.dumps(runtime))
        target = work / dest.name
        subprocess.run([cmd[0], str(exe), str(original), str(target)], check=True)
        os.replace(target, dest)


if __name__ == "__main__":
    patch(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
