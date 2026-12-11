## Requirements

- macOS 13 or later on `arm64` or `x86_64`;
- [OBS Studio 30](https://github.com/obsproject/obs-studio/releases/tag/30.0.0);
- Command Line Tools for Xcode, CMake 3.28 or later, Ninja, and Python 3.12.

## Build

1. Install OBS Studio at `/Applications/OBS.app`.

2. Install the dependencies and wait for the installation to complete:

```bash
xcode-select --install
brew install cmake ninja python@3.12
```

3. Open Terminal and navigate to the source directory.
On Apple silicon, run Terminal without Rosetta.

```bash
cd /path/to/obs-track
export DEVELOPER_DIR=/Library/Developer/CommandLineTools

TRACK_JOBS=2 ./scripts/macos/Setup.command --bazel-root "$PWD/.deps/bazel"
TRACK_JOBS=2 ./scripts/macos/Build.command --check-gpu
```

- `Setup.command` downloads the dependencies and the model, then builds OpenCV.
- `Build.command` builds the plugin, runs the tests, and checks frame processing. The initial build may take several tens of minutes.
- `TRACK_JOBS` specifies the number of parallel build jobs.

If OBS Studio is installed in a different location, specify its path during setup:

```bash
TRACK_JOBS=2 ./scripts/macos/Setup.command \
  --obs "/path/to/OBS.app" \
  --bazel-root "$PWD/.deps/bazel"
```

4. Once the build completes successfully, the plugin archive will be available in `stage`.

## Installation and Uninstallation

For a prebuilt release, choose the ZIP matching your OBS architecture (`arm64` or `x86_64`). Quit OBS with **⌘Q**, extract the entire release, and run `scripts/macos/Install.command` from the extracted directory.

If you built from source, close OBS Studio and run the following command from the project directory:

```bash
./scripts/macos/Install.command
```

To update, close OBS Studio and repeat the installation using the new package.

To uninstall, close OBS Studio and run:

```bash
./scripts/macos/Uninstall.command
```

## Rebuilding After Changes

A standard rebuild uses the existing dependency cache:

```bash
TRACK_JOBS=2 ./scripts/macos/Rebuild.command --check-gpu
```

If only files in `src/` have changed, you can skip building the MediaPipe bridge:

```bash
TRACK_JOBS=2 ./scripts/macos/Rebuild.command --plugin-only --check-gpu
```

After changing the OpenCV build options, run `Setup.command` again using the same OBS Studio and cache paths, then start the build. If you have moved the project directory, repeat the setup process as well.

After rebuilding, close OBS Studio and run `Install.command`.

## Packaging

After building, run:

```bash
./scripts/macos/Package.command --revision 1
```

The distribution archive will be available in `dist/`. It contains the plugin package and the install and uninstall commands. For the next release, specify a new version number.

By default, local ad hoc code signing is used without Apple notarization. To sign with a Developer ID certificate and submit for notarization:

```bash
./scripts/macos/Package.command --revision 1 \
  --identity "Developer ID Application: NAME (TEAMID)" \
  --notary-profile "PROFILE"
```

The signing certificate and `notarytool` profile must be configured in advance.