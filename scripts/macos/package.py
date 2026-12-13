import argparse

import common as c
from bundle import release


def package():
    parser = argparse.ArgumentParser(description="Package a completed macOS build")
    parser.add_argument("--format", choices=("zip", "dmg", "both"), default="zip",
                        help="release format (default: zip)")
    parser.add_argument("--revision", default="2")
    parser.add_argument("--identity", help="Developer ID Application signing identity")
    parser.add_argument(
        "--notary-profile", help="Submit to Apple using this local Keychain profile"
    )
    parser.add_argument(
        "--architecture",
        choices=("all", "native", "arm64", "x86_64"),
        default="all"
    )
    args = parser.parse_args()

    saved = c.ARCH, c.STAGE, c.PAYLOAD

    if args.architecture == "all":
        architectures = ("arm64", "x86_64")
    elif args.architecture == "native":
        architectures = (c.ARCH,)
    else:
        architectures = (args.architecture,)

    try:
        for arch in architectures:
            stage = c.ROOT / "stage" / arch
            payload = f"{c.NAME}-{arch}.zip"
            c.check(
                (stage / c.BUNDLE).is_dir()
                and (stage / payload).is_file()
                and (stage / (payload + ".sha256")).is_file(),
                f"Missing completed build for {arch}: {stage}",
            )

        for arch in architectures:
            c.ARCH = arch
            c.STAGE = c.ROOT / "stage" / arch
            c.PAYLOAD = f"{c.NAME}-{arch}.zip"
            release(args.revision, args.identity, args.notary_profile, args.format)
    finally:
        c.ARCH, c.STAGE, c.PAYLOAD = saved


if __name__ == "__main__":
    c.main(package, build_tools=False)
