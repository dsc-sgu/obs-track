#!/usr/bin/env python3
"""Install a developer stage using the native Linux package manager."""
import argparse
import fcntl
import os
from pathlib import Path
import subprocess
import sys
import sysconfig
import tempfile

from uninstall import native_format, copy_entry, layout, present, required_files, restore_files


def main():
    scripts = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true")
    mode.add_argument("--restore", type=Path, metavar="BACKUP")
    parser.add_argument("--revision", type=int, default=1)
    parser.add_argument("--format", choices=("deb", "rpm"), default=native_format())
    args = parser.parse_args()
    if args.restore:
        os.execv(sys.executable, [sys.executable, str(scripts / "uninstall.py"), "--format", args.format, "--restore", str(args.restore)])
    pack = [sys.executable, str(scripts / "package.py"), "--format", args.format]
    if args.check:
        os.execv(sys.executable, [*pack, "--check"])
    root = Path(os.getenv("DESTDIR") or "/").resolve()
    if root == Path("/"):
        os.execv(sys.executable, [*pack, "--install", "--revision", str(args.revision)])

    if args.format == "rpm":
        parser.error("Use --format rpm with the native system or extract the RPM into a test root.")
    # Preserve the previous DESTDIR interface for creating an unpacked test image.
    build = scripts.parent.parent / "build/linux"
    triplet = sysconfig.get_config_var("MULTIARCH")
    files = required_files(triplet)
    old = layout(triplet)[0].parent / "libtrack_mediapipe.so"
    backups = root / "var/backups/obs-track-filter"
    backups.mkdir(parents=True, exist_ok=True)
    with (build / ".build.lock").open("a") as build_lock, (backups / ".install.lock").open("a") as lock:
        fcntl.flock(build_lock, fcntl.LOCK_SH)
        fcntl.flock(lock, fcntl.LOCK_EX)
        subprocess.run([*pack, "--check"], check=True)
        backup = Path(tempfile.mkdtemp(dir=backups, prefix="before-"))
        for relative in [*files, old]:
            if present(root / relative):
                copy_entry(root / relative, backup / relative)
        (backup / "snapshot-complete").touch()
        print("Backup:", backup, flush=True)
        try:
            for relative in files:
                copy_entry(build / "stage" / relative, root / relative)
            (root / old).unlink(missing_ok=True)
        except (KeyboardInterrupt, OSError):
            restore_files(backup, root, [*files, old])
            raise
    print("Test image:", root)


if __name__ == "__main__":
    try:
        main()
    except (OSError, subprocess.CalledProcessError) as exc:
        sys.exit(str(exc))
