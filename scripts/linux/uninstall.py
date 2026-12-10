#!/usr/bin/env python3
"""Remove OBS Tracking Person or restore a saved manual installation."""
import argparse
import fcntl
import os
from pathlib import Path
import shutil
import subprocess
import sys
import sysconfig
import tempfile

PACKAGE = "obs-track-filter"
DATA = Path("usr/share/obs/obs-plugins") / PACKAGE


def native_format():
    # Keep DEB as the default in Debian images that also install RPM tools.
    return "rpm" if Path("/etc/fedora-release").is_file() else "deb"


def layout(triplet):
    plugins = Path("usr/lib") / triplet / "obs-plugins"
    module = plugins / "obs-track-filter.so"
    bridge = plugins / "obs-track-filter-runtime/libtrack_mediapipe.so"
    return module, bridge


def required_files(triplet):
    module, bridge = layout(triplet)
    return [module, bridge, DATA / "mediapipe/pose_landmarker_lite.task",
            DATA / "effects/track_crop.effect", DATA / "locale/en-US.ini", DATA / "locale/ru-RU.ini"]


def present(path):
    return path.exists() or path.is_symlink()


def copy_entry(src, dst):
    dst.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dst.parent, prefix=".obs-track-") as temp:
        new = Path(temp) / "file"
        shutil.copy2(src, new, follow_symlinks=False)
        if os.geteuid() == 0:
            info = src.lstat()
            os.chown(new, info.st_uid, info.st_gid, follow_symlinks=False)
        new.replace(dst)


def restore_files(backup, root, files):
    for rel in files:
        if present(backup / rel):
            copy_entry(backup / rel, root / rel)
        else:
            (root / rel).unlink(missing_ok=True)


def dpkg_query(root, *args):
    opts = [] if root == Path("/") else ["--admindir=" + str(root / "var/lib/dpkg")]
    return subprocess.run(["dpkg-query", *opts, *args], text=True, capture_output=True)


def manual_change(root, backup, triplet):
    paths = required_files(triplet)
    paths.append(paths[0].parent / "libtrack_mediapipe.so")
    old_graphs = [DATA / "mediapipe" / ("track_pose_" + mode + ".pbtxt") for mode in ("cpu", "gpu")]
    backups = root / "var/backups" / PACKAGE
    if backup:
        backup = backup.resolve()
        if backup.parent != backups.resolve() or not (backup / "snapshot-complete").is_file():
            sys.exit(f"Expected a completed snapshot under {backups}")
        paths.extend(rel for rel in old_graphs if present(backup / rel))
    else:
        paths.extend(old_graphs)
        paths = [rel for rel in paths if present(root / rel)]
        if not paths:
            print("Plugin is already absent.")
            return

    backups.mkdir(parents=True, exist_ok=True)
    with (backups / ".install.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        for rel in paths:
            dst = root / rel
            if present(dst) and not (dst.is_file() or dst.is_symlink()):
                sys.exit(f"Expected a file: {dst}")
            owner = dpkg_query(root, "-S", "/" + rel.as_posix())
            if owner.returncode == 0:
                sys.exit("The package manager owns this path: " + owner.stdout.strip())
            if root == Path("/") and owner.returncode != 1:
                sys.exit(owner.stderr.strip() or "Cannot read the dpkg database")
        if backup:
            restore_files(backup, root, paths)
            print("Restored:", backup)
            return
        snapshot = Path(tempfile.mkdtemp(dir=backups, prefix="before-"))
        for rel in paths:
            if present(root / rel):
                copy_entry(root / rel, snapshot / rel)
        (snapshot / "snapshot-complete").touch()
        print("Backup:", snapshot, flush=True)
        try:
            for rel in paths:
                (root / rel).unlink(missing_ok=True)
        except (OSError, KeyboardInterrupt):
            restore_files(snapshot, root, paths)
            raise
        dirs = [layout(triplet)[1].parent, DATA / "mediapipe", DATA / "effects", DATA / "locale", DATA]
        for rel in dirs:
            try:
                (root / rel).rmdir()
            except OSError:
                pass
        print("Manual plugin installation removed.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--restore", metavar="BACKUP", type=Path)
    parser.add_argument("--format", choices=("deb", "rpm"), default=native_format())
    args = parser.parse_args()
    root = Path(os.getenv("DESTDIR") or "/").resolve()
    if args.format == "rpm":
        if args.restore or root != Path("/"):
            parser.error("RPM removal uses the native package manager. Manual snapshots are for DEB installations.")
        helper = Path(__file__).resolve().with_name("uninstall-rpm.sh")
        os.execvp("bash", ["bash", str(helper)])
    status = dpkg_query(root, "-W", "-f=${db:Status-Status}", PACKAGE)
    if status.returncode not in (0, 1) and root == Path("/"):
        sys.exit(status.stderr.strip() or "Cannot read the dpkg database")
    managed = status.returncode == 0 and status.stdout.strip() not in ("not-installed", "config-files")
    if managed and args.restore:
        sys.exit("Remove the managed package before restoring a manual snapshot.")
    if managed:
        if root != Path("/"):
            sys.exit("Use the package manager for this target root.")
        sudo = [] if os.geteuid() == 0 else ["sudo"]
        subprocess.run([*sudo, "apt-get", "-o", "APT::Get::AutomaticRemove=false", "remove", PACKAGE], check=True)
        return
    if root == Path("/") and os.geteuid() != 0:
        os.execvp("sudo", ["sudo", "/usr/bin/python3", "-I", os.fspath(Path(__file__).resolve()), *sys.argv[1:]])
    manual_change(root, args.restore, sysconfig.get_config_var("MULTIARCH"))


if __name__ == "__main__":
    try:
        main()
    except (OSError, subprocess.CalledProcessError) as exc:
        sys.exit(str(exc))
