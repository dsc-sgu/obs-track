#!/usr/bin/env python3
"""Compare the CPU and GPU modes of the installed OBS tracking bridge (Linux, ABI 4)."""

import argparse
import ctypes as C
import math
import multiprocessing
import os
from pathlib import Path
import shutil
from statistics import median
import subprocess
import sys
import sysconfig
import tempfile
import time


WIDTH, HEIGHT = 640, 360
FRAME_BYTES = WIDTH * HEIGHT * 4
ABI_VERSION = 4
_libdirs = (Path("/usr/lib") / (sysconfig.get_config_var("MULTIARCH") or ""),
            Path("/usr/lib64"), Path("/usr/lib"))
_bridges = [p / "obs-plugins/obs-track-filter-runtime/libtrack_mediapipe.so" for p in _libdirs]
DEFAULT_BRIDGE = next((p for p in _bridges if p.is_file()), _bridges[0])
DEFAULT_MODEL = Path("/usr/share/obs/obs-plugins/obs-track-filter/mediapipe/pose_landmarker_lite.task")


class Config(C.Structure):
    _fields_ = [("resource_root", C.c_char_p), ("graph_path", C.c_char_p), ("delegate", C.c_int)]


class Person(C.Structure):
    _fields_ = [(name, C.c_float) for name in (
        "center_x", "center_y", "head_y", "bbox_left", "bbox_top", "bbox_right", "bbox_bottom"
    )] + [("appearance", C.c_float * 12)]


class Result(C.Structure):
    _fields_ = [
        ("completed_timestamp_us", C.c_uint64), ("center_x", C.c_float), ("head_y", C.c_float),
        ("has_pose", C.c_int), ("person_count", C.c_uint32), ("persons", Person * 6),
    ]


def open_bridge(path):
    lib = C.CDLL(os.fspath(path))
    specs = (
        ("track_mp_api_version", C.c_uint32, []),
        ("track_mp_create", C.c_void_p, [C.POINTER(Config)]),
        ("track_mp_destroy", None, [C.c_void_p]),
        ("track_mp_last_error", C.c_char_p, [C.c_void_p]),
        ("track_mp_submit_rgba", C.c_int, [
            C.c_void_p, C.POINTER(C.c_uint8), C.c_int, C.c_int, C.c_int, C.c_uint64
        ]),
        ("track_mp_latest_result", C.c_int, [C.c_void_p, C.POINTER(Result)]),
    )
    for name, returns, arguments in specs:
        fn = getattr(lib, name)
        fn.argtypes, fn.restype = arguments, returns
    version = lib.track_mp_api_version()
    if version != ABI_VERSION:
        raise RuntimeError(f"bridge ABI {version}, expected {ABI_VERSION}")
    return lib


def bridge_error(lib, handle):
    return (lib.track_mp_last_error(handle) or b"").decode(errors="replace")


def run_frames(lib, handle, raw, fps, mode):
    count = raw.stat().st_size // FRAME_BYTES
    frame = (C.c_uint8 * FRAME_BYTES)()
    result = Result()
    latencies = []
    with_people = 0
    last_start = 0.0
    with raw.open("rb") as stream:
        for index in range(count):
            if stream.readinto(frame) != FRAME_BYTES:
                raise RuntimeError(f"incomplete input frame {index + 1}")
            time.sleep(max(0.0, last_start + 1 / fps - time.monotonic()))
            timestamp = 1_000_000 + index * 1_000_000 // fps
            last_start = time.monotonic()
            print(f"{mode} frame={index + 1}/{count} submit", flush=True)
            if not lib.track_mp_submit_rgba(handle, frame, WIDTH * 4, WIDTH, HEIGHT, timestamp):
                raise RuntimeError(bridge_error(lib, handle) or "submit failed")
            while True:
                got_result = lib.track_mp_latest_result(handle, C.byref(result))
                error = bridge_error(lib, handle)
                if error:
                    raise RuntimeError(f"frame {index + 1}: {error}")
                if got_result and result.completed_timestamp_us == timestamp:
                    break
                if time.monotonic() - last_start >= (30 if index == 0 else 15):
                    raise RuntimeError(f"frame {index + 1}: timeout waiting for its result")
                time.sleep(0.002)
            elapsed = (time.monotonic() - last_start) * 1000
            if result.person_count > len(result.persons):
                raise RuntimeError(f"invalid person_count={result.person_count}")
            latencies.append(elapsed)
            with_people += int(result.person_count > 0)
            print(f"{mode} frame={index + 1}/{count} ms={elapsed:.1f} people={result.person_count}", flush=True)
    return (f"completed={count}/{count} with_people={with_people}/{count} "
            f"first_ms={latencies[0]:.1f} median_after_first_ms={median(latencies[1:]):.1f} "
            f"max_after_first_ms={max(latencies[1:]):.1f}")


def trial(mode, bridge, model, raw, fps):
    try:
        print(f"{mode} opening {bridge}", flush=True)
        lib = open_bridge(bridge)
        config = Config(os.fsencode(model.parent), os.fsencode(model), int(mode == "GPU"))
        print(f"{mode} creating task", flush=True)
        start = time.monotonic()
        handle = lib.track_mp_create(C.byref(config))
        if not handle:
            raise RuntimeError(bridge_error(lib, None) or "task creation failed")
        try:
            print(f"{mode} init_ms={(time.monotonic() - start) * 1000:.1f}", flush=True)
            summary = run_frames(lib, handle, raw, fps, mode)
        except Exception as exc:
            print(f"{mode} ERROR {exc}", flush=True)
            raise SystemExit(1)
        finally:
            print(f"{mode} closing task", flush=True)
            lib.track_mp_destroy(handle)
        print(f"{mode} SUMMARY {summary}", flush=True)
    except (OSError, AttributeError, RuntimeError) as exc:
        print(f"{mode} ERROR {exc}", flush=True)
        raise SystemExit(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("video", type=Path, nargs="?", default=Path.home() / "test.mp4")
    parser.add_argument("--start", type=float, default=0, help="start of a segment with people, in seconds")
    parser.add_argument("--fps", type=int, default=5, choices=(5, 10, 15, 30), help="sampling and submission limit")
    parser.add_argument("--bridge", type=Path, default=DEFAULT_BRIDGE)
    parser.add_argument("--model", type=Path, default=DEFAULT_MODEL)
    args = parser.parse_args()
    if not math.isfinite(args.start) or args.start < 0:
        parser.error("--start must be a finite, nonnegative number of seconds")
    for path in (args.video, args.bridge, args.model):
        if not path.is_file():
            parser.error(f"missing file: {path}")
    if not shutil.which("ffmpeg"):
        parser.error("ffmpeg is required")

    status = 0
    with tempfile.TemporaryDirectory(prefix="obs-pose-check-") as tmp:
        raw = Path(tmp) / "frames.rgba"
        filters = (f"fps={args.fps},scale={WIDTH}:{HEIGHT}:force_original_aspect_ratio=decrease,"
                   f"pad={WIDTH}:{HEIGHT}:(ow-iw)/2:(oh-ih)/2,setsar=1")
        subprocess.run([
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-threads", "1",
            "-ss", str(args.start), "-i", os.fspath(args.video.resolve()), "-map", "0:v:0",
            "-filter_threads", "1", "-vf", filters, "-frames:v", str(8 * args.fps),
            "-threads", "1", "-pix_fmt", "rgba", "-f", "rawvideo", os.fspath(raw),
        ], check=True, timeout=90)
        frames, extra = divmod(raw.stat().st_size, FRAME_BYTES)
        if frames < 2 or extra:
            parser.error("need at least two complete frames; try an earlier --start")
        print(f"Input: {frames} frames at {args.fps} Hz, {WIDTH}x{HEIGHT}. "
              f"Budget per frame: {1000 / args.fps:.1f} ms.", flush=True)
        for mode in ("CPU", "GPU"):
            process = multiprocessing.get_context("spawn").Process(
                target=trial, args=(mode, args.bridge.resolve(), args.model.resolve(), raw, args.fps))
            process.start()
            try:
                process.join(90)
                if process.is_alive():
                    print(f"{mode} ERROR run exceeded 90 s; see the last reported stage", flush=True)
                    status = 1
            finally:
                if process.is_alive():
                    process.kill()
                process.join()
            if process.exitcode:
                print(f"{mode} exit={process.exitcode}", flush=True)
                status = 1
    return status


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, subprocess.SubprocessError) as exc:
        sys.exit(str(exc))
