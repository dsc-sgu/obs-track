"""Inspect a native OBS stage before publishing distribution packages."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import zipfile

from uninstall import DATA, PACKAGE

SCRIPTS = Path(__file__).resolve().parent
SOURCE = SCRIPTS.parent.parent
BUILD = SOURCE / "build/linux"
MODEL = DATA / "mediapipe/pose_landmarker_lite.task"
RUNTIME = Path("obs-track-filter-runtime/libtrack_mediapipe.so")
METADATA = "obs-track-build.json"
ARCHES = {"Advanced Micro Devices X86-64": ("amd64", "x86_64"),
          "AArch64": ("arm64", "aarch64")}
CV_NAME = re.compile(r"libopencv_(\w+)\.so\.(\d+(?:\.\d+)*)")


def output(*args, cwd=None):
    return subprocess.check_output(args, cwd=cwd, text=True, env={**os.environ, "LC_ALL": "C"}).strip()


def project_version():
    text = (SOURCE / "CMakeLists.txt").read_text()
    match = re.search(r"project\(\s*obs-track-filter\s+VERSION\s+(\d+\.\d+\.\d+)\s", text, re.I)
    if not match:
        raise ValueError("Cannot determine the plugin version from CMakeLists.txt")
    return match[1]


def library_names(path, tag):
    return re.findall(r"\(" + tag + r"\)[^\n]*?\[([^\]]+)\]", output("readelf", "-dW", path))


def elf_arch(path):
    header = output("readelf", "-hW", path)
    fields = dict(line.strip().split(":", 1) for line in header.splitlines() if ":" in line)
    machine = fields.get("Machine", "").strip()
    if (fields.get("Class", "").strip() != "ELF64" or "little endian" not in fields.get("Data", "")
            or not fields.get("Type", "").strip().startswith("DYN") or machine not in ARCHES):
        raise ValueError(f"Expected a supported 64-bit ELF shared object: {path}")
    return ARCHES[machine]


def check_exports(path, required):
    names = set()
    for row in output("readelf", "--dyn-syms", "--wide", path).splitlines():
        fields = row.split()
        if (len(fields) >= 8 and fields[3] == "FUNC" and fields[4] == "GLOBAL"
                and fields[5] in ("DEFAULT", "PROTECTED") and fields[6] != "UND"):
            names.add(fields[7].split("@")[0])
    missing = required - names
    if missing:
        raise ValueError(f"{path.name} is missing: {', '.join(sorted(missing))}")


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def installed_cv():
    version = output("pkg-config", "--modversion", "opencv4")
    libdir = Path(output("pkg-config", "--variable=libdir", "opencv4")).resolve()
    names = library_names(libdir / "libopencv_core.so", "SONAME")
    if len(names) != 1 or not CV_NAME.fullmatch(names[0]) or not names[0].startswith("libopencv_core.so."):
        raise ValueError(f"Cannot identify OpenCV core under {libdir}")
    return version, names[0], libdir


class Stage:
    def __init__(self, path):
        self.root = path.resolve()
        matches = [p for pattern in ("usr/lib/obs-plugins", "usr/lib64/obs-plugins", "usr/lib/*/obs-plugins")
                   for p in self.root.glob(pattern) if (p / (PACKAGE + ".so")).is_file()]
        if len(matches) != 1:
            raise ValueError(f"Expected one staged {PACKAGE}.so under {self.root}/usr. Run scripts/linux/build.sh.")
        plugins = matches[0].relative_to(self.root)
        self.module = plugins / (PACKAGE + ".so")
        self.bridge = plugins / RUNTIME
        data = self.root / DATA
        required = {MODEL, DATA / "effects/track_crop.effect", DATA / "locale/en-US.ini", DATA / "locale/ru-RU.ini"}
        entries = set()
        for p in data.rglob("*"):
            if p.is_symlink() or not p.is_dir():
                entries.add(p.relative_to(self.root))
        self.files = [self.module, self.bridge, *sorted(required | entries)]
        for rel in self.files:
            p = self.root / rel
            if p.resolve() != p or not p.is_file() or not p.stat().st_size:
                raise ValueError(f"Missing, linked or empty staged file: {p}")
        with zipfile.ZipFile(self.root / MODEL) as task:
            for name in ("pose_detector.tflite", "pose_landmarks_detector.tflite"):
                with task.open(name) as entry:
                    if entry.read(8)[4:] != b"TFL3":
                        raise ValueError(f"Invalid TensorFlow Lite model: {name}")
        binaries = [self.root / rel for rel in (self.module, self.bridge)]
        self.arch = elf_arch(binaries[0])
        if elf_arch(binaries[1]) != self.arch:
            raise ValueError("OBS module and bridge have different architectures")
        check_exports(binaries[0], {"obs_module_load", "obs_module_ver", "obs_module_set_pointer"})
        check_exports(binaries[1], {"track_mp_" + n for n in
                                     ("api_version", "create", "destroy", "submit_rgba", "latest_result", "last_error")})
        needed = [library_names(p, "NEEDED") for p in binaries]
        if not any(n.startswith("libobs.so.") for n in needed[0]):
            raise ValueError("Staged OBS module has no libobs runtime dependency")
        self.cv_names = {n for names in needed for n in names if n.startswith("libopencv_")}
        self.version = project_version()
        self.build_cv = None
        meta = self.root / METADATA
        if meta.exists():
            record = json.loads(meta.read_text())
            if (record["version"] != self.version or
                    record["sha256"] != [digest(p) for p in binaries]):
                raise ValueError("Build metadata and staged binaries differ. Refresh the stage.")
            self.build_cv = record["opencv_version"]
            self.cv_names.add(record["opencv_core"])
        self.cv_abi()

    def cv_abi(self):
        names = [CV_NAME.fullmatch(n) for n in self.cv_names]
        if not all(names) or len({m[2] for m in names}) > 1:
            raise ValueError(f"Mixed or unversioned OpenCV ABI in stage: {sorted(self.cv_names)}")
        return names[0][2] if names else None

    def opencv(self, version=None):
        version = version or self.build_cv
        if version and not re.fullmatch(r"4\.\d+\.\d+(?:\.\d+)?", version):
            raise ValueError(f"Invalid OpenCV 4 version: {version}")
        if self.build_cv and version != self.build_cv:
            raise ValueError(f"OpenCV version differs from stage metadata: {self.build_cv}")
        abi = self.cv_abi()
        if version:
            major, minor = version.split(".")[:2]
            expected = f"{int(major)}{int(minor):02d}"
            if abi and abi != expected:
                raise ValueError(f"OpenCV ABI mismatch: expected .so.{expected} for {version}, found .so.{abi}")
            abi = expected
        if not abi:
            raise ValueError("No OpenCV SONAME or build metadata. Pass --opencv-version from the original build.")
        names = self.cv_names | {"libopencv_core.so." + abi}
        return version, sorted(names)

    def record_build(self):
        version, core, _ = installed_cv()
        self.cv_names.add(core)
        self.opencv(version)
        record = {"version": self.version, "opencv_version": version, "opencv_core": core,
                  "sha256": [digest(self.root / p) for p in (self.module, self.bridge)]}
        (self.root / METADATA).write_text(json.dumps(record, indent=2) + "\n")
