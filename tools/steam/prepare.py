#!/usr/bin/env python3
"""Build the macOS Steamworks.NET bindings for a staged Raft.app."""

import argparse
import hashlib
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import zipfile


REVISION = "a3fe8091f7237eef3f38becc3faa29b2dc6f9ce9"  # upstream 20.2.0
PACKAGE = "com.rlabrecque.steamworks.net"
ARCHIVE_HASH = "46c0fa6282d64e2d8a66633c7633eab77feecd560feb373f8f2191376e846175"
WINDOWS_BINDINGS_HASH = "c8e11438cd3c16780d963ea15ac55eda9669999712f06c18d5e5e1dd5d1d6cf3"
WINDOWS_API_HASH = "a44e5537939ae4eebc69000589aa9b2437a667813a1657cc779198bae9b815a9"
NATIVE = "steam_api.bundle/Contents/MacOS/libsteam_api.dylib"
RUNTIME_VERSION = "8.0.34"
RUNTIME_HASH = {
    "arm64": "7f0eef5544daafc6e7674f86b2ac5291f59f1a060e5540c74be5f7fe8e76654297e8164e6cdc98e0c7a6bb76d9577578ec5452667077515380e5d45d9214d9d1",
    "x64": "09572f5f37a2b69f9dbaa1a01baa370ee74c6ac353ca451bde0fdd795c40c0081266a9990636d07dc518021a272ff097b0878dfa9da8a6ec4e49274a9eee5ac4",
}


def verify(path, expected):
    with path.open("rb") as stream:
        digest = hashlib.sha512() if len(expected) == 128 else hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != expected:
        raise ValueError(f"Unrecognized {digest.name} for {path.name}: {digest.hexdigest()}")


def download(url, path, expected):
    with urllib.request.urlopen(url, timeout=90) as incoming, path.open("wb") as target:
        shutil.copyfileobj(incoming, target)
    verify(path, expected)


def bootstrap_compiler(work):
    host = {"arm64": "arm64", "x86_64": "x64"}.get(platform.machine())
    if sys.platform != "darwin" or not host:
        raise ValueError("A local .NET SDK is required for cross-building on this host")
    filename = f"dotnet-runtime-{RUNTIME_VERSION}-osx-{host}.tar.gz"
    url = f"https://builds.dotnet.microsoft.com/dotnet/Runtime/{RUNTIME_VERSION}/{filename}"
    download(url, work / filename, RUNTIME_HASH[host])
    runtime = work / "dotnet-runtime"
    runtime.mkdir()
    subprocess.run(["/usr/bin/tar", "-xzf", str(work / filename), "-C", str(runtime)], check=True)
    package = "microsoft.net.compilers.toolset"
    nuget = f"https://api.nuget.org/v3-flatcontainer/{package}/4.12.0/{package}.4.12.0.nupkg"
    archive_path = work / "compiler.zip"
    download(nuget, archive_path, "fe24ef31a6ffcb7c49383d2fd362763dee291ad9b9d98cc0c19ef80203b99ebc")
    with zipfile.ZipFile(archive_path) as archive:
        for item in archive.namelist():
            if item.startswith("tasks/netcore/bincore/"):
                archive.extract(item, work)
    return [str(runtime / "dotnet"), str(work / "tasks/netcore/bincore/csc.dll")]


def compiler(editor, work):
    if editor:
        for path in ("Contents/Resources/Scripting/MonoBleedingEdge", "Contents/MonoBleedingEdge"):
            mono = editor / path
            exe = mono / "bin/mono"
            csc = mono / "lib/mono/4.5/csc.exe"
            if exe.is_file() and csc.is_file():
                return [str(exe), str(csc)]
        raise ValueError(f"Missing Mono compiler in {editor}")
    dotnet = shutil.which("dotnet")
    if dotnet:
        sdks = subprocess.check_output([dotnet, "--list-sdks"], text=True).splitlines()
        for line in reversed(sdks):
            version, _, base = line.partition(" [")
            csc = Path(base.rstrip("]")) / version / "Roslyn/bincore/csc.dll"
            # The save-path generator executed by this toolchain targets .NET 8.
            # Older SDKs still report a usable csc.dll even if that runtime is absent.
            major = version.partition(".")[0]
            if major.isdecimal() and int(major) >= 8 and csc.is_file():
                return [dotnet, str(csc)]
    # The Unity launch scripts in MonoBleedingEdge may contain build-machine
    # paths. Use the actual mono executable and compiler assembly above.
    for candidate in sorted(Path("/Applications/Unity/Hub/Editor").glob("*/Unity.app"), reverse=True):
        try:
            return compiler(candidate, work)
        except ValueError:
            continue
    print("Downloading temporary .NET runtime and C# compiler for Steamworks.NET.", flush=True)
    return bootstrap_compiler(work)


def get_sources(work):
    archive_path = work / "steamworks.tar.gz"
    url = f"https://codeload.github.com/rlabrecque/Steamworks.NET/tar.gz/{REVISION}"
    download(url, archive_path, ARCHIVE_HASH)
    sources = []
    prefix = f"Steamworks.NET-{REVISION}/"
    runtime = prefix + PACKAGE + "/Runtime/"
    plugins = prefix + PACKAGE + "/Plugins/"
    with tarfile.open(archive_path) as archive:
        for info in archive:
            if not info.isfile():
                continue
            if info.name.startswith(runtime) and info.name.endswith(".cs"):
                destination = work / "Runtime" / info.name[len(runtime):]
                sources.append(destination)
            elif info.name in (plugins + NATIVE, plugins + "steam_api.bundle/Contents/Info.plist"):
                destination = work / "Plugins" / info.name[len(plugins):]
            elif info.name == prefix + "LICENSE.txt":
                destination = work / "Steamworks.NET-LICENSE.txt"
            else:
                continue
            destination.parent.mkdir(exist_ok=True, parents=True)
            with archive.extractfile(info) as src, destination.open("wb") as dst:
                shutil.copyfileobj(src, dst)
    (work / "Plugins" / NATIVE).chmod(0o755)
    return sorted(sources)


def prepare(source, app, editor):
    data = source / "Raft_Data"
    managed = data / "Managed"
    binding = PACKAGE + ".dll"
    verify(managed / binding, WINDOWS_BINDINGS_HASH)
    verify(data / "Plugins/x86_64/steam_api64.dll", WINDOWS_API_HASH)
    contents = app / "Contents"
    target_data = contents / "Resources/Data"
    target_managed = target_data / "Managed"
    if not target_managed.is_dir() or target_managed.resolve() == managed.resolve():
        raise ValueError("Expected the Managed directory of a separate staged macOS app")
    alias = contents / "Libraries/libsteam_api.dylib"
    native = contents / "Plugins" / NATIVE
    if (alias.exists() or alias.is_symlink()) and alias.resolve() != native.resolve():
        raise ValueError(f"Conflicting staged library at {alias}")
    with tempfile.TemporaryDirectory(prefix="mraft-steam-") as temp:
        work = Path(temp)
        command = compiler(editor, work)
        sources = get_sources(work)
        refs = ["mscorlib", "System", "System.Core", "netstandard", "UnityEngine.CoreModule"]
        response = work / "compile.rsp"
        defines = "UNITY_STANDALONE,UNITY_STANDALONE_OSX,UNITY_64,UNITY_2017_1_OR_NEWER"
        args = ["-nologo", "-nostdlib+", "-target:library", "-optimize+",
                "-define:" + defines, f'-out:"{binding}"']
        args.extend(f'-reference:"{managed / (name + ".dll")}"' for name in refs)
        args.extend(f'"{item.relative_to(work)}"' for item in sources)
        response.write_text("\n".join(args) + "\n", encoding="utf-8")
        subprocess.run(command + ["-noconfig", "@compile.rsp"], cwd=work, check=True)
        # All files are installed in the caller's unpublished staging directory.
        shutil.copyfile(work / binding, target_managed / binding)
        shutil.copytree(work / "Plugins", contents / "Plugins", dirs_exist_ok=True)
        alias.parent.mkdir(exist_ok=True)
        if not alias.is_symlink():
            alias.symlink_to("../Plugins/" + NATIVE)
        shutil.copyfile(work / "Steamworks.NET-LICENSE.txt", contents / "Resources/Steamworks.NET-LICENSE.txt")
    print("Steamworks.NET 20.2.0 compiled for macOS. Installed Steam API 1.57.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True, help="original Windows Raft install")
    parser.add_argument("--app", type=Path, required=True, help="writable, staged macOS app")
    parser.add_argument("--editor", type=Path, help="Unity.app containing a C# compiler")
    args = parser.parse_args()
    try:
        prepare(args.source.resolve(), args.app.resolve(), args.editor.resolve() if args.editor else None)
    except (OSError, ValueError, tarfile.TarError, zipfile.BadZipFile, subprocess.SubprocessError) as error:
        sys.exit(f"Steam preparation failed: {error}")


if __name__ == "__main__":
    main()
