"""Translate the local game's renderer payloads into a private macOS staging tree."""

import argparse
from collections import Counter
import gc
import hashlib
import os
from pathlib import Path
import re
import subprocess
import tempfile

import UnityPy

from programs import convert_compute, convert_shader
from toolchain import prepare_tools


class Translators:
    def __init__(self, work):
        self.vkd3d, self.cross = prepare_tools(work)
        self.cache = {}
        self.diagnostics = Counter()

    def translate(self, dxbc, compute):
        digest = hashlib.sha256(dxbc).digest()
        if digest not in self.cache:
            spirv = self.run([self.vkd3d, "-x", "dxbc-tpf", "-b", "spirv-binary",
                              "--buffer-uav=storage-buffer", "-"], dxbc)
            command = [self.cross, "-", "--msl", "--msl-version", "20300",
                       "--msl-texture-buffer-native"]
            if compute:
                command += ["--rename-entry-point", "main", "computeMain", "comp"]
            self.cache[digest] = self.run(command, spirv).decode()
        return self.cache[digest]

    def run(self, command, payload):
        result = subprocess.run(command, input=payload, capture_output=True, timeout=120)
        detail = result.stderr.decode(errors="replace").strip()
        if result.returncode or not result.stdout:
            raise RuntimeError(f"{Path(command[0]).name} failed: {detail}")
        self.diagnostics.update(set(detail.splitlines()))
        return result.stdout


def convert_file(path, translators):
    counts = {"Shader": 0, "ComputeShader": 0}
    classes = {"ComputeShader": convert_compute, "Shader": convert_shader}
    with path.open("rb") as stream:
        env = UnityPy.load(stream)
        for obj in env.objects:
            kind = obj.type.name
            if kind not in classes:
                continue
            tree = obj.read_typetree()
            try:
                if classes[kind](tree, translators.translate):
                    obj.save_typetree(tree)
                    counts[kind] += 1
            except Exception as error:
                name = tree.get("m_ParsedForm", {}).get("m_Name") or tree.get("m_Name")
                raise RuntimeError(f"{path.name} {kind} {obj.path_id} ({name}): {error}") from error
        if not any(counts.values()):
            return
        contents = env.file.save()

    # Verify the serialized object table and types after UnityPy has encoded the
    # generated payloads. Stage files may be hard-linked to the Windows source.
    # An atomic replacement breaks that link without modifying the input inode.
    fresh = UnityPy.load(contents)
    if {(o.path_id, o.type.name) for o in env.objects} != {(o.path_id, o.type.name) for o in fresh.objects}:
        raise ValueError(f"{path.name}: object table changed")
    for obj in fresh.objects:
        if obj.type.name == "Shader" and 14 not in obj.read_typetree()["platforms"]:
            raise ValueError(f"{path.name}: missing Metal shader after serialization")
        if obj.type.name == "ComputeShader":
            if not any(v["targetRenderer"] == 16 for v in obj.read_typetree()["variants"]):
                raise ValueError(f"{path.name}: missing Metal compute shader after serialization")
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".mraft-", delete=False) as out:
            temporary = Path(out.name)
            out.write(contents)
        temporary.chmod(path.stat().st_mode & 0o777)
        os.replace(temporary, path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)
    print(f"{path.name}: {counts['Shader']} shaders, {counts['ComputeShader']} compute shaders", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("windows", type=Path)
    parser.add_argument("stage", type=Path)
    parser.add_argument("work", type=Path)
    args = parser.parse_args()
    source, stage = args.windows.resolve(), args.stage.resolve()
    if source == stage or source in stage.parents or stage in source.parents:
        parser.error("Windows input and Mac staging paths must be separate")
    if not (source / "globalgamemanagers").is_file() or not (stage / "resources.assets").is_file():
        parser.error("expected a Windows Raft_Data directory and a populated Mac staging directory")
    files = sorted(p for p in source.iterdir() if p.suffix == ".assets" or re.fullmatch(r"level\d+", p.name))
    files.append(source / "Resources" / "unity_builtin_extra")
    tools = Translators(args.work)
    for original in files:
        target = stage / original.relative_to(source)
        if target.is_symlink() or stage not in target.resolve().parents:
            parser.error(f"unexpected staging symlink: {target}")
        convert_file(target, tools)
        gc.collect()
    print(f"Translated {len(tools.cache)} distinct DXBC programs.", flush=True)
    for diagnostic, count in tools.diagnostics.most_common():
        print(f"{count} program(s): {diagnostic}", flush=True)


if __name__ == "__main__":
    main()
