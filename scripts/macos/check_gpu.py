"""Exercise the built or installed bridge with the packaged model in a fresh process."""

import argparse
import os
from pathlib import Path

import common as c


def frame_check(plugin, *, gpu, two=False):
    checker = c.BUILD / "plugin/bridge-frame-check"
    library = plugin / "Contents/Frameworks" / c.BRIDGE
    model = plugin / "Contents/Resources/mediapipe" / c.MODEL
    c.check(checker.is_file(), f"Missing {checker}. Run ./scripts/macos/Build.command first.")
    c.check(library.is_file(), f"Missing {library}. Build or install the plugin first.")
    c.verify_model(model)
    env = {
        k: v
        for k, v in os.environ.items()
        if k != "TRACK_MEDIAPIPE_BRIDGE" and not k.startswith("DYLD_")
    }
    flags = (["--gpu"] if gpu else []) + (["--two"] if two else [])
    c.run(checker, library, model, *flags, env=env, timeout=180)


def check_gpu():
    parser = argparse.ArgumentParser(description="Run pose inference using Metal")
    parser.add_argument("--installed", action="store_true", help="check the installed user bundle")
    parser.add_argument("--two", action="store_true", help="read a 640x360 RGBA frame from stdin and require two people")
    args = parser.parse_args()
    parent = (Path.home() / "Library/Application Support/obs-studio/plugins"
              if args.installed else c.STAGE)
    frame_check(parent / c.BUNDLE, gpu=True, two=args.two)


if __name__ == "__main__":
    c.main(check_gpu, build_tools=False)
