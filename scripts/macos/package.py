import argparse

import common as c
from bundle import release


def package():
    parser = argparse.ArgumentParser(description="Build a macOS user ZIP from the tested stage")
    parser.add_argument("--revision", default="2")
    parser.add_argument("--identity", help="Developer ID Application signing identity")
    parser.add_argument(
        "--notary-profile", help="Submit to Apple using this local Keychain profile"
    )
    args = parser.parse_args()
    release(args.revision, args.identity, args.notary_profile)


if __name__ == "__main__":
    c.main(package, build_tools=False)
