#!/usr/bin/env python3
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
RELEASE_LICENSES = {
    "Tracking-Person.txt": ROOT / "LICENSE",
    "MediaPipe.txt": ROOT / "bridge/mediapipe-c-0.10.35/LICENSE",
    "SIMDe.txt": ROOT / "licenses/SIMDe.txt",
}
BRIDGE_FUNCTIONS = {"track_mp_" + name for name in (
    "api_version", "create", "destroy", "submit_rgba", "latest_result", "last_error"
)}
WEAK_STRING_METHODS = {
    "_ZNKSt7__cxx1112basic_stringIcSt11char_traitsIcESaIcEE6substrEmm",
    "_ZNSt7__cxx1112basic_stringIcSt11char_traitsIcESaIcEE4swapERS4_",
    "_ZNSt7__cxx1112basic_stringIcSt11char_traitsIcESaIcEEaSEOS4_",
}


def output(*cmd):
    return subprocess.check_output(cmd, env=ENV, text=True, stderr=subprocess.STDOUT)


def public_symbols(path):
    for line in output("readelf", "--dyn-syms", "--wide", path).splitlines():
        fields = line.split()
        if len(fields) < 8 or not re.fullmatch(r"[0-9]+:", fields[0]):
            continue
        kind, binding, visibility, section, name = fields[3:8]
        if section == "UND" or binding == "LOCAL" or visibility in {"HIDDEN", "INTERNAL"}:
            continue
        yield name, kind, binding, visibility


def check_exports(path, *, bridge):
    required = BRIDGE_FUNCTIONS if bridge else {"obs_module_load", "obs_module_ver", "obs_module_set_pointer"}
    found, unexpected, weak = set(), [], set()
    for name, kind, binding, visibility in public_symbols(path):
        if name in required and kind == "FUNC" and binding == "GLOBAL" and visibility in {"DEFAULT", "PROTECTED"}:
            found.add(name)
        elif bridge:
            if name in WEAK_STRING_METHODS and (kind, binding, visibility) == ("FUNC", "WEAK", "DEFAULT"):
                weak.add(name)
            else:
                unexpected.append(f"{kind} {binding} {visibility} {name}")
    errors = [f"Missing public C function: {name}" for name in sorted(required - found)]
    errors += [f"Unexpected public symbol: {symbol}" for symbol in unexpected]
    if errors:
        raise ValueError(f"{path}: " + "\n".join(errors))
    return len(found), len(weak)


def elf_dynamic(path):
    rows = re.findall(r"\((NEEDED|SONAME|RUNPATH|RPATH)\)[^\n]*?\[([^\]]+)\]",
                      output("readelf", "-dW", path))
    return {tag: [value for kind, value in rows if kind == tag]
            for tag in ("NEEDED", "SONAME", "RUNPATH", "RPATH")}


def inspect(bundle, *, architecture=None, native=True):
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
    architecture = architecture or platform.machine()
    if architecture not in ARCHES.values() or (native and architecture != platform.machine()):
        raise ValueError(f"Unsupported architecture for this check: {architecture}")
    needed, obs_abi, floors = set(), [], {}
    for rel in [module, bridge, *sorted(private.values())]:
        path = bundle / rel
        header = output("readelf", "-hW", path)
        machine = re.search(r"^\s*Machine:\s*(.*)$", header, re.M)
        if (not machine or ARCHES.get(machine[1]) != architecture or "ELF64" not in header
                or "little endian" not in header or not re.search(r"Type:\s+DYN\b", header)):
            raise ValueError(f"Expected {architecture} ELF64 shared object: {rel}")
        if rel in (module, bridge):
            check_exports(path, bridge=(rel == bridge))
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
    if native:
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
        license_dir = Path("licenses")
        extra.update({license_dir / name: path for name, path in RELEASE_LICENSES.items()})
        if license_dir / "OpenCV-LICENSE" in files:
            extra[license_dir / "zlib.txt"] = ROOT / "licenses/zlib-OpenCV-4.6.0.txt"
        with (
            archive.open("wb") as raw,
            gzip.GzipFile(fileobj=raw, filename="", mode="wb", mtime=0) as stream,
            tarfile.open(fileobj=stream, mode="w|") as tar,
        ):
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


RECEIPT = ".track-package.json"


def plugin_version():
    return re.search(r"project\(obs-track-filter VERSION ([\d.]+) ",
                     (ROOT / "CMakeLists.txt").read_text())[1]


def file_hashes(bundle, files):
    result = {}
    for rel in sorted(files):
        with (bundle / rel).open("rb") as stream:
            result[rel.as_posix()] = hashlib.file_digest(stream, "sha256").hexdigest()
    return result


def environment():
    obs = re.search(r"\b(\d+)\.\d+(?:\.\d+)?", output("obs", "--version"))
    if not obs:
        raise ValueError("Could not identify the target OBS executable")
    os_info = platform.freedesktop_os_release()
    target = os_info["ID"] + (os_info.get("VERSION_ID", "") if os_info["ID"] == "ubuntu" else "")
    if not re.fullmatch(r"[a-z0-9.]+", target):
        raise ValueError(f"Unsupported target label: {target}")
    return target, os_info.get("PRETTY_NAME", target), obs[0]


def record_stage(stage):
    bundle = stage / NAME
    files, arch, abi, floors = inspect(bundle)
    target, pretty, obs = environment()
    receipt = {"schema": 1, "target_label": target, "hashes": file_hashes(bundle, files),
               "info": {"plugin": plugin_version(), "target": pretty, "obs": obs,
                        "architecture": arch, "libobs": abi, "required_symbol_versions": floors}}
    path = stage / RECEIPT
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=stage, delete=False) as f:
        temp = Path(f.name)
        try:
            json.dump(receipt, f, indent=2)
            f.write("\n")
        except BaseException:
            temp.unlink(missing_ok=True)
            raise
    temp.replace(path)
    print(f"Native validation recorded: {path}")


def find_stage(arch, override):
    if override is not None:
        return override.resolve()
    candidates = sorted(p for p in (ROOT / "build").glob(f"linux-*-{arch}/stage")
                        if (p / RECEIPT).is_file())
    if len(candidates) != 1:
        raise ValueError(f"Expected exactly one recorded {arch} stage, found {len(candidates)}. "
                         f"Specify --stage-{arch} explicitly.")
    return candidates[0]


def prepare_recorded(stage, arch, revision):
    receipt = json.loads((stage / RECEIPT).read_text(encoding="utf-8"))
    if receipt.get("schema") != 1:
        raise ValueError(f"Unsupported validation receipt: {stage}")
    info = receipt["info"]
    bundle = stage / NAME
    files, actual, abi, floors = inspect(bundle, architecture=arch, native=False)
    if (info["architecture"] != actual or info["plugin"] != plugin_version()
            or info["libobs"] != abi or info["required_symbol_versions"] != floors
            or receipt["hashes"] != file_hashes(bundle, files)):
        raise ValueError(f"Stage changed or receipt does not match: {stage}; validate it again on {arch}")
    target = receipt["target_label"]
    if not re.fullmatch(r"[a-z0-9.]+", target):
        raise ValueError(f"Invalid target label: {target}")
    obs = re.fullmatch(r"(\d+)\.\d+(?:\.\d+)?", info["obs"])
    if not obs:
        raise ValueError(f"Invalid recorded OBS version: {stage}")
    name = f"{NAME}_linux-{arch}.tar.gz"
    info = dict(info)
    if revision is not None:
        info["revision"] = revision
    return bundle, name, files, info


def package_all(args):
    plans = [prepare_recorded(find_stage(arch, override), arch, args.revision)
             for arch, override in (("x86_64", args.stage_x86_64), ("aarch64", args.stage_aarch64))]
    for bundle, name, files, info in plans:
        print(f"Stage OK: {bundle}, {info['architecture']}, native receipt verified")
        if not args.check:
            dest = args.out / name
            publish(bundle, dest, files, info)
            print(f"Archive: {dest}")


def main():
    parser = argparse.ArgumentParser(description="Package both validated Linux architectures by default, or check/package a specific stage.")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--check-bridge", type=Path, metavar="LIBRARY", help="check the bridge exports before CMake")
    source.add_argument("--stage", type=Path, help="CMake install prefix containing obs-track-filter/")
    source.add_argument("--all", action="store_true", help=argparse.SUPPRESS)  # legacy alias for default mode
    parser.add_argument("--stage-x86_64", type=Path, help="override recorded x86_64 stage in dual packaging mode")
    parser.add_argument("--stage-aarch64", type=Path, help="override recorded aarch64 stage in dual packaging mode")
    parser.add_argument("--record-stage", action="store_true", help="record a native validation receipt for --stage")
    parser.add_argument("--out", type=Path, default=ROOT / "dist")
    parser.add_argument("--check", action="store_true", help="validate without publishing")
    parser.add_argument("--revision", type=int, help="optional positive release revision (metadata only)")
    parser.add_argument("--portable", action="store_true",
                        help="publish the shared x86_64 archive from the Ubuntu 24.04 / OBS 30 baseline")
    args = parser.parse_args()
    if args.revision is not None and args.revision < 1:
        parser.error("--revision must be a positive integer")
    if args.stage is None and args.check_bridge is None:
        if args.portable or args.record_stage:
            parser.error("--portable and --record-stage require an explicit --stage")
        package_all(args)
        return
    if args.stage_x86_64 is not None or args.stage_aarch64 is not None:
        parser.error("stage overrides require dual packaging mode (no --stage or --check-bridge)")
    if args.record_stage:
        if not args.stage or args.portable or args.check or args.revision is not None:
            parser.error("--record-stage requires --stage without --portable, --check or --revision")
        record_stage(args.stage.resolve())
        return
    if args.check_bridge:
        if args.portable or args.check or args.revision is not None:
            parser.error("--check-bridge is a standalone check")
        count, weak = check_exports(args.check_bridge, bridge=True)
        print(f"Bridge exports OK: {count} C API functions, {weak} weak std::string helpers.")
        return
    bundle = args.stage.resolve() / NAME
    files, arch, abi, floors = inspect(bundle)
    summary = f"Stage OK: {bundle}, {arch}, {', '.join(abi)}, {floors}"
    if args.check and not args.portable:
        print(summary)
        return
    obs = re.search(r"\b(\d+)\.\d+(?:\.\d+)?", output("obs", "--version"))
    if not obs:
        raise ValueError("Could not identify the target OBS executable")
    os_info = platform.freedesktop_os_release()
    target = os_info["ID"] + (os_info.get("VERSION_ID", "") if os_info["ID"] == "ubuntu" else "")
    if not re.fullmatch(r"[a-z0-9.]+", target):
        raise ValueError(f"Unsupported target label: {target}")
    if args.portable:
        baseline_abi = {"libobs.so.0", "libobs-frontend-api.so.0"}
        if (target, obs[1], arch) != ("ubuntu24.04", "30", "x86_64") or set(abi) != baseline_abi:
            raise ValueError("--portable requires Ubuntu 24.04, OBS 30, x86_64 and the libobs .so.0 ABI")
    print(summary)
    if args.check:
        return
    version = re.search(r"project\(obs-track-filter VERSION ([\d.]+) ", (ROOT / "CMakeLists.txt").read_text())[1]
    name = f"{NAME}_linux-{arch}.tar.gz"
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
