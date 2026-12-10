#!/usr/bin/env python3
"""Verify and publish a portable OBS plugin built for the current Linux target."""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tarfile
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
NAME = "obs-track-filter"
BIN = Path("bin/64bit")
BRIDGE = BIN / "obs-track-filter-runtime"
CV_DIR = BRIDGE / "opencv"
MODEL = Path("data/mediapipe/pose_landmarker_lite.task")
CV_NAME = re.compile(r"libopencv_[a-z0-9_]+\.so\.[0-9]+(?:\.[0-9]+)*")
ARCHES = {"Advanced Micro Devices X86-64": "x86_64", "AArch64": "aarch64"}
ENV = {k: v for k, v in os.environ.items() if not k.startswith("LD_")}
ENV["LC_ALL"] = "C"


def output(*cmd):
    return subprocess.check_output(cmd, env=ENV, text=True, stderr=subprocess.STDOUT)


def elf_dynamic(path):
    rows = re.findall(r"\((NEEDED|SONAME|RUNPATH|RPATH)\)[^\n]*?\[([^\]]+)\]",
                      output("readelf", "-dW", path))
    return {tag: [value for kind, value in rows if kind == tag]
            for tag in ("NEEDED", "SONAME", "RUNPATH", "RPATH")}


def inspect(bundle):
    if not bundle.is_dir() or bundle.is_symlink():
        raise ValueError(f"Expected plugin directory: {bundle}")
    files = set()
    for path in bundle.rglob("*"):
        if path.is_symlink() or not (path.is_dir() or path.is_file()):
            raise ValueError(f"Unsupported archive entry: {path}")
        if path.is_file():
            files.add(path.relative_to(bundle))
    module = BIN / (NAME + ".so")
    bridge = BRIDGE / "libtrack_mediapipe.so"
    required = {module, bridge, MODEL, Path("data/effects/track_crop.effect"),
                Path("data/locale/en-US.ini"), Path("data/locale/ru-RU.ini")}
    for path in sorted(required):
        if path not in files or not (bundle / path).stat().st_size:
            raise ValueError(f"Missing or empty file: {path}")
    with zipfile.ZipFile(bundle / MODEL) as task:
        for name in ("pose_detector.tflite", "pose_landmarks_detector.tflite"):
            with task.open(name) as entry:
                if entry.read(8)[4:] != b"TFL3":
                    raise ValueError(f"Invalid model: {name}")
    private = {path.name: path for path in files if path.parent == CV_DIR}
    license_path = Path("licenses/OpenCV-LICENSE")
    if private and (license_path not in files or not (bundle / license_path).stat().st_size):
        raise ValueError("Private OpenCV requires a non-empty licenses/OpenCV-LICENSE")
    extra = {Path("bundle-info.json"), Path("README.md"), Path("INSTALL-LINUX.md")}
    for path in files - required - set(private.values()) - extra:
        if path.parts[0] not in ("data", "licenses"):
            raise ValueError(f"Unexpected staged file: {path}")
    architecture = platform.machine()
    if architecture not in ARCHES.values():
        raise ValueError(f"Unsupported native architecture: {architecture}")
    needed, obs_abi, floors = set(), [], {}
    for rel in [module, bridge, *sorted(private.values())]:
        path = bundle / rel
        header = output("readelf", "-hW", path)
        machine = re.search(r"^\s*Machine:\s*(.*)$", header, re.M)
        if (not machine or ARCHES.get(machine[1]) != architecture or "ELF64" not in header
                or "little endian" not in header or not re.search(r"Type:\s+DYN\b", header)):
            raise ValueError(f"Expected native {architecture} ELF64 shared object: {rel}")
        elf = elf_dynamic(path)
        paths = [p for value in elf["RPATH"] + elf["RUNPATH"] for p in value.split(":")]
        if any(p not in ("$ORIGIN", "$ORIGIN/opencv") for p in paths):
            raise ValueError(f"Non-portable loader search path in {rel}: {paths}")
        needed.update(n for n in elf["NEEDED"] if n.startswith("libopencv_"))
        if rel == module:
            obs_abi = sorted(n for n in elf["NEEDED"] if n.startswith("libobs"))
            if not any(n.startswith("libobs.so.") for n in obs_abi):
                raise ValueError("Module is not linked to a versioned libobs")
        elif rel.parent == CV_DIR and (not CV_NAME.fullmatch(rel.name) or elf["SONAME"] != [rel.name]):
            raise ValueError(f"OpenCV file name does not match its SONAME: {rel}")
        versions = output("readelf", "--version-info", path).partition("Version needs section")[2]
        for tag, ver in re.findall(r"Name: (GLIBCXX|GLIBC|CXXABI)_([0-9.]+)", versions):
            floors[tag] = max(floors.get(tag, ()), tuple(map(int, ver.split("."))))
    if needed - private.keys():
        raise ValueError("Missing private OpenCV: " + ", ".join(sorted(needed - private.keys())))
    for rel in (module, bridge, *sorted(private.values())):
        links = output("ldd", "-r", bundle / rel)
        if re.search(r"not found|undefined symbol", links):
            raise ValueError(f"Unresolved dependency in {rel}:\n{links}")
        for name, found in re.findall(r"^\s*(libopencv_\S+)\s+=>\s+(.*?)\s+\(0x", links, re.M):
            if name not in private or Path(found).resolve() != bundle / private[name]:
                raise ValueError(f"{rel} resolves {name} outside the bundle: {found}")
    return files, architecture, obs_abi, {k: ".".join(map(str, v)) for k, v in sorted(floors.items())}


def publish(bundle, dest, files, info):
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as temp:
        archive = Path(temp) / dest.name
        metadata = Path(temp) / "bundle-info.json"
        metadata.write_text(json.dumps(info, indent=2) + "\n", encoding="utf-8")
        extra = {Path(metadata.name): metadata, Path("README.md"): ROOT / "README.md"}
        with archive.open("wb") as raw, gzip.GzipFile(fileobj=raw, filename="", mode="wb", mtime=0) as stream:
            with tarfile.open(fileobj=stream, mode="w|") as tar:
                for path in sorted(files | extra.keys()):
                    source = extra.get(path, bundle / path)
                    item = tar.gettarinfo(str(source), str(Path(NAME) / path))
                    item.uid = item.gid = item.mtime = 0
                    item.uname = item.gname = "root"
                    item.mode = 0o644
                    with source.open("rb") as contents:
                        tar.addfile(item, contents)
        with archive.open("rb") as stream:
            checksum = hashlib.file_digest(stream, "sha256").hexdigest()
        archive.replace(dest)
        dest.with_name(dest.name + ".sha256").write_text(f"{checksum}  {dest.name}\n", encoding="ascii")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stage", type=Path, required=True, help="CMake install prefix containing obs-track-filter/")
    parser.add_argument("--out", type=Path, default=ROOT / "dist")
    parser.add_argument("--check", action="store_true", help="validate without publishing")
    parser.add_argument("--revision", type=int, help="optional positive release revision")
    parser.add_argument("--portable", action="store_true",
                        help="publish the shared x86_64 archive from the Ubuntu 24.04 / OBS 30 baseline")
    args = parser.parse_args()
    if args.revision is not None and args.revision < 1:
        parser.error("--revision must be a positive integer")
    bundle = args.stage.resolve() / NAME
    files, arch, abi, floors = inspect(bundle)
    print(f"Stage OK: {bundle}; {arch}; {', '.join(abi)}; {floors}")
    if args.check:
        return
    obs = re.search(r"\b(\d+)\.\d+(?:\.\d+)?", output("obs", "--version"))
    if not obs:
        raise ValueError("Could not identify the target OBS executable")
    os_info = platform.freedesktop_os_release()
    target = os_info["ID"] + (os_info.get("VERSION_ID", "") if os_info["ID"] == "ubuntu" else "")
    if not re.fullmatch(r"[a-z0-9.]+", target):
        raise ValueError(f"Unsupported target label: {target}")
    version = re.search(r"project\(obs-track-filter VERSION ([\d.]+) ", (ROOT / "CMakeLists.txt").read_text())[1]
    if args.portable:
        baseline_abi = {"libobs.so.0", "libobs-frontend-api.so.0"}
        if (target, obs[1], arch) != ("ubuntu24.04", "30", "x86_64") or set(abi) != baseline_abi:
            raise ValueError("--portable requires Ubuntu 24.04, OBS 30, x86_64 and the libobs .so.0 ABI")
        suffix = f"linux-{arch}.tar.gz"
    else:
        suffix = f"linux-{target}-obs{obs[1]}-{arch}.tar.gz"
    name = f"{NAME}-{suffix}" if args.revision is None else f"{NAME}-{args.revision}_{suffix}"
    dest = args.out / name
    info = {"plugin": version, "target": os_info.get("PRETTY_NAME", target),
            "obs": obs[0], "architecture": arch, "libobs": abi,
            "required_symbol_versions": floors}
    if args.revision is not None:
        info["revision"] = args.revision
    publish(bundle, dest, files, info)
    print(f"Archive: {dest}")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as exc:
        sys.exit(f"{exc.cmd[0]} failed: {exc.output.strip() if exc.output else exc}")
    except (OSError, ValueError, KeyError, zipfile.BadZipFile) as exc:
        sys.exit(str(exc))
