"""Build a native Fedora RPM from a verified stage without relinking it."""
from pathlib import Path
import re
import subprocess
import tarfile

from stage import DATA, PACKAGE, RUNTIME, SCRIPTS, digest, output


def make_rpm(temp, stage, revision, cv_version, license_id):
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9.+() -]*", license_id):
        raise ValueError("Invalid RPM license expression")
    version, cv_names = stage.opencv(cv_version)
    arch = output("rpm", "--eval", "%{_arch}")
    if arch != stage.arch[1]:
        raise ValueError(f"RPM target is {arch}, staged ELF architecture is {stage.arch[1]}")
    libdir = Path(output("rpm", "--eval", "%{_libdir}"))
    datadir = Path(output("rpm", "--eval", "%{_datadir}"))
    if not libdir.is_absolute() or not datadir.is_absolute():
        raise ValueError("Cannot determine the target RPM installation paths")
    plugins = libdir.relative_to("/") / "obs-plugins"
    resources = datadir.relative_to("/") / "obs/obs-plugins" / PACKAGE
    destinations = {stage.module: plugins / stage.module.name, stage.bridge: plugins / RUNTIME}
    destinations.update({p: resources / p.relative_to(DATA) for p in stage.files if p not in destinations})
    for subdir in ("SOURCES", "SPECS", "BUILD", "BUILDROOT", "RPMS", "SRPMS"):
        (temp / subdir).mkdir()
    with tarfile.open(temp / "SOURCES/payload.tar.gz", "w:gz", compresslevel=3) as tar:
        for rel, dest in destinations.items():
            src = stage.root / rel
            info = tar.gettarinfo(str(src), dest.as_posix())
            info.mode = 0o755 if rel in (stage.bridge, stage.module) else 0o644
            info.uid = info.gid = 0
            info.uname = info.gname = "root"
            with src.open("rb") as stream:
                tar.addfile(info, stream)
    requires = {n + "()(64bit)" for n in cv_names}
    if version:
        requires.add("opencv-core%{?_isa} >= " + version)
    spec = (SCRIPTS / "obs-track-filter.spec.in").read_text()
    for name, value in {"VERSION": stage.version, "REVISION": str(revision), "LICENSE": license_id,
                        "OPENCV_REQUIRES": "\n".join("Requires:       " + d for d in sorted(requires))}.items():
        spec = spec.replace("@" + name + "@", value)
    spec_path = temp / "SPECS/obs-track-filter.spec"
    spec_path.write_text(spec)
    subprocess.run(["rpmbuild", "--define", f"_topdir {temp}", "-bb", str(spec_path)], check=True)
    rpms = list((temp / "RPMS").rglob("*.rpm"))
    if len(rpms) != 1:
        raise ValueError(f"Expected one binary RPM, found {len(rpms)}")
    rpm = rpms[0]
    info = output("rpm", "-qp", "--qf", "%{NAME} %{VERSION} %{ARCH} %{FILEDIGESTALGO}", rpm)
    if info != f"{PACKAGE} {stage.version} {arch} 8":
        raise ValueError(f"Unexpected RPM metadata or digest algorithm: {info}")
    manifest = output("rpm", "-qp", "--qf", r"[%{FILENAMES}\t%{FILEDIGESTS}\n]", rpm)
    actual = {}
    for line in manifest.splitlines():
        name, _, file_digest = line.partition("\t")
        if file_digest:
            actual[name] = file_digest
    expected = {"/" + str(dest): digest(stage.root / rel) for rel, dest in destinations.items()}
    if actual != expected:
        raise ValueError("RPM payload paths or SHA-256 digests differ from stage")
    deps = set(output("rpm", "-qp", "--requires", rpm).splitlines())
    if not {n + "()(64bit)" for n in cv_names}.issubset(deps):
        raise ValueError("Missing versioned OpenCV requirements in RPM")
    return rpm

