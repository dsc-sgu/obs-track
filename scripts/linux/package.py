#!/usr/bin/env python3
"""Package the staged native OBS module, private MediaPipe bridge and model."""
import argparse
import fcntl
import os
from contextlib import nullcontext
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile

from rpm_package import make_rpm
from stage import BUILD, DATA, PACKAGE, SCRIPTS, SOURCE, Stage, installed_cv, library_names, output
from uninstall import layout


def opencv_runtime(stage, requested):
    version, core, libdir = installed_cv()
    floor, names = stage.opencv(requested or stage.build_cv or version)
    abi = core.split(".so.")[1]
    if core not in names:
        raise ValueError(f"OpenCV ABI mismatch: stage needs {names}, packaging SDK provides {core}")
    packages = set()
    paths = []
    for name in sorted(names):
        path = libdir / name
        if not re.fullmatch(r"libopencv_[a-zA-Z0-9_]+\.so\." + re.escape(abi), name) or not path.is_file():
            raise ValueError(f"OpenCV ABI mismatch: {name}, expected .so.{abi} under {libdir}")
        library = path.resolve(strict=True)
        if library_names(library, "SONAME") != [name]:
            raise ValueError(f"OpenCV SONAME does not match {path}")
        owner = output("dpkg-query", "-S", library)
        match = re.fullmatch(r"([a-z0-9][a-z0-9+.-]*)(?::[a-z0-9-]+)?: " + re.escape(str(library)), owner)
        if not match or match[1].endswith("-dev"):
            raise ValueError(f"No unique distribution runtime package owns {library}")
        packages.add(match[1])
        paths.append(path)
    return floor, abi, sorted(packages), paths


def package_dependencies(temp, binaries, cv_packages, cv_version):
    control_dir = temp / "debian"
    control_dir.mkdir(exist_ok=True)
    (control_dir / "control").write_text(
        f"Source: {PACKAGE}\nSection: video\nPriority: optional\n"
        "Maintainer: OBS Tracking Person build <builder@localhost>\n\n"
        f"Package: {PACKAGE}\nArchitecture: any\nDescription: OBS person tracking filter\n")
    report = output("dpkg-shlibdeps", "-O", *["-e" + str(p) for p in binaries], cwd=temp)
    line = next((s for s in report.splitlines() if s.startswith("shlibs:Depends=")), None)
    if not line or not line.partition("=")[2]:
        raise ValueError("dpkg-shlibdeps returned no runtime dependencies")
    deps = {s.strip() for s in line.partition("=")[2].split(",")}
    for name in cv_packages:
        # Preserve any tighter floor inferred from the actual imported symbols.
        minimum = cv_version
        deps.discard(name)
        for dep in list(deps):
            match = re.fullmatch(re.escape(name) + r" \(>= ([^()]+)\)", dep)
            if match:
                if subprocess.run(["dpkg", "--compare-versions", match[1], "gt", minimum]).returncode == 0:
                    minimum = match[1]
                deps.remove(dep)
        deps.add(f"{name} (>= {minimum})")
    for name, relation in (("obs-studio", "obs-studio (>= 30.0.0)"), ("libegl1", "libegl1"), ("libgles2", "libgles2")):
        if not any(d.split()[0] == name for d in deps):
            deps.add(relation)
    return ", ".join(sorted(deps))


def script(path, body):
    path.write_text("#!/bin/sh\nset -eu\n" + body)
    path.chmod(0o755)


def maintainer_scripts(control, triplet, owned_files, cv_paths):
    module, _ = layout(triplet)
    old = module.parent / "libtrack_mediapipe.so"
    # On first adoption keep an undo snapshot of files from hand installations.
    files = " ".join(shlex.quote(str(rel)) for rel in [*owned_files, old])
    script(control / "preinst", f'''[ "$1" = install ] || exit 0
root=${{DPKG_ROOT:-}}
cd "${{root:-/}}"
backups="$root/var/backups/obs-track-filter"
backup=
for file in {files}; do
    [ -f "$file" ] || [ -L "$file" ] || continue
    if dpkg-query -S "/$file" >/dev/null 2>&1; then continue; fi
    if [ -z "$backup" ]; then
        mkdir -p "$backups"
        backup=$(mktemp -d "$backups/before-XXXXXXXX")
    fi
    cp -a --parents -- "$file" "$backup/"
done
if [ -n "$backup" ]; then
    touch "$backup/snapshot-complete"
    echo "Previous installation saved in $backup"
fi
''')
    checks = " ".join(shlex.quote(str(p)) for p in cv_paths)
    script(control / "postinst", f'''[ "$1" = configure ] || exit 0
root=${{DPKG_ROOT:-}}
for lib in {checks}; do
    [ -s "$root$lib" ] && [ -r "$root$lib" ] || {{ echo "Required OpenCV library missing: $lib" >&2; exit 1; }}
done
old="$root/{old}"
if [ -f "$old" ] || [ -L "$old" ]; then
    if dpkg-query -S "/{old}" >/dev/null 2>&1; then
        echo "Another package owns $old; inspect it if OBS reports a duplicate." >&2
    else
        backups="$root/var/backups/obs-track-filter"
        mkdir -p "$backups"
        saved=$(mktemp -d "$backups/old-bridge-XXXXXXXX")
        mv -- "$old" "$saved/"
        echo "Previous top-level bridge moved to $saved"
    fi
fi
''')


def make_deb(temp, release, stage, revision, cv_version):
    arch = output("dpkg", "--print-architecture")
    if stage.arch[0] != arch or output("dpkg-architecture", "-qDEB_HOST_ARCH") != arch:
        raise ValueError(f"Build DEB for the native target architecture. Stage is {stage.arch[0]}, dpkg is {arch}.")
    triplet = output("dpkg-architecture", "-qDEB_HOST_MULTIARCH")
    version = f"{stage.version}-{revision}"
    package_dir = temp / "debian" / PACKAGE
    control = package_dir / "DEBIAN"
    control.mkdir(parents=True)
    package_dir.chmod(0o755)
    module, bridge = layout(triplet)
    dests = {stage.module: module, stage.bridge: bridge}
    files = [dests.get(rel, rel) for rel in stage.files]
    for rel, target in zip(stage.files, files):
        dest = package_dir / target
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(stage.root / rel, dest)
        dest.chmod(0o644)
    binaries = [package_dir / module, package_dir / bridge]
    for binary in binaries:
        binary.chmod(0o755)
    cv_version, abi, cv_packages, cv_paths = opencv_runtime(stage, cv_version)
    depends = package_dependencies(temp, binaries, cv_packages, cv_version)
    (control / "control").write_text(
        f"Package: {PACKAGE}\nVersion: {version}\nArchitecture: {arch}\n"
        "Section: video\nPriority: optional\nMaintainer: OBS Tracking Person build <builder@localhost>\n"
        f"Depends: {depends}\nDescription: MediaPipe multi-person tracking filter for OBS Studio\n")
    (control / "control").chmod(0o644)
    maintainer_scripts(control, triplet, files, cv_paths)
    for entry in package_dir.rglob("*"):
        if entry.is_dir():
            entry.chmod(0o755)
    deb = release / f"{PACKAGE}_{version}_{arch}.deb"
    subprocess.run(["dpkg-deb", "--root-owner-group", "--build", package_dir, deb],
                   env={**os.environ, "TMPDIR": str(temp)}, check=True)
    if output("dpkg-deb", "-f", deb, "Depends") != depends:
        raise ValueError("Binary control dependency verification failed")
    print(f"OpenCV {cv_version}, ABI .so.{abi}: {', '.join(cv_packages)}", flush=True)
    return deb


def publish(dist, temp, package, fmt, install):
    # The release directory has the same name as its archive after extraction.
    folder = temp / package.stem
    folder.mkdir()
    target = folder / package.name
    shutil.copyfile(package, target)
    names = ("install.sh", "uninstall.py") if fmt == "deb" else ("install-rpm.sh", "uninstall-rpm.sh")
    scripts = folder / "scripts"
    scripts.mkdir()
    for name in names:
        shutil.copyfile(SCRIPTS / name, scripts / name)
        (scripts / name).chmod(0o755)
    guide = "INSTALL-" + fmt.upper() + ".md"
    shutil.copyfile(SOURCE / guide, folder / guide)
    if install:
        subprocess.run(["bash", scripts / names[0], target], check=True)
        return
    archive = temp / (folder.name + ".tar.gz")
    with tarfile.open(archive, "w:gz", compresslevel=3) as tar:
        tar.add(folder, arcname=folder.name)
    # Serialize publication when multiple jobs produce the same release.
    dest_fd = os.open(dist, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(dest_fd, fcntl.LOCK_EX)
        prev = temp / "previous-package"
        dest = dist / target.name
        if dest.exists():
            os.link(dest, prev)
        target.replace(dest)
        try:
            archive.replace(dist / archive.name)
        except OSError:
            if prev.exists():
                prev.replace(dest)
            else:
                dest.unlink()
            raise
    finally:
        os.close(dest_fd)
    print("Package:", dist / target.name)
    print("Release:", dist / archive.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--check", action="store_true", help="validate staged files")
    action.add_argument("--record-opencv", action="store_true", help="record OpenCV from the original build machine")
    action.add_argument("--install", action="store_true", help="install locally with the native package manager")
    parser.add_argument("--format", choices=("deb", "rpm"), default="deb")
    parser.add_argument("--stage", type=Path, default=BUILD / "stage")
    parser.add_argument("--out", type=Path, default=SOURCE / "dist")
    parser.add_argument("--revision", type=int, default=1)
    parser.add_argument("--opencv-version", help="OpenCV version from the original build")
    parser.add_argument("--license", default="LicenseRef-Unspecified", help="RPM license expression")
    args = parser.parse_args()
    if args.revision < 1:
        parser.error("revision must be a positive integer")
    path = args.stage.resolve()
    if args.check or args.record_opencv:
        stage = Stage(path)
        if args.record_opencv:
            stage.record_build()
        if stage.cv_names or args.opencv_version:
            _, required = stage.opencv(args.opencv_version)
            print("Required OpenCV:", ", ".join(required))
        print("Staged files OK:", path)
        return
    dist = args.out.resolve()
    if not args.install:
        dist.mkdir(parents=True, exist_ok=True)
    # A copied stage can be packaged even from a read-only source tree.
    lock_path = path.parent / ".build.lock"
    with lock_path.open("rb") if lock_path.is_file() else nullcontext() as lock:
        if lock:
            fcntl.flock(lock, fcntl.LOCK_SH)
        stage = Stage(path)
        with tempfile.TemporaryDirectory(dir=None if args.install else dist, prefix=".release-") as tmp:
            temp = Path(tmp)
            if args.format == "deb":
                package = make_deb(temp, temp, stage, args.revision, args.opencv_version)
                publish(dist, temp, package, "deb", args.install)
            else:
                # RPM build macros expect a topdir without whitespace.
                with tempfile.TemporaryDirectory(dir="/tmp", prefix="track-rpm-") as rpm_top:
                    package = make_rpm(Path(rpm_top), stage, args.revision, args.opencv_version, args.license)
                    publish(dist, temp, package, "rpm", args.install)


if __name__ == "__main__":
    try:
        main()
    except (KeyError, OSError, ValueError, zipfile.BadZipFile, subprocess.CalledProcessError) as exc:
        sys.exit(str(exc))
